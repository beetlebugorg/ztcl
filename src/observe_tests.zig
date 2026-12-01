//! Tests of the observe service (`observe.zig`): a program with known
//! activity gives a known snapshot, a wrong token gets no answer, a
//! subscription gives the rows that changed, and no script command
//! reaches the service.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const observe = tcl.observe;
const localsock = tcl.localsock;
const testing = std.testing;

const Paths = struct {
    address: [128]u8 = undefined,
    address_len: usize = 0,
    token: [128]u8 = undefined,
    token_len: usize = 0,

    fn init(tag: []const u8) Paths {
        var p: Paths = .{};
        const pid = localsock.pid();
        const a = if (builtin.os.tag == .windows)
            std.fmt.bufPrint(&p.address, "\\\\.\\pipe\\ztcl-observe-test-{s}-{d}", .{ tag, pid }) catch unreachable
        else
            std.fmt.bufPrint(&p.address, "/tmp/ztcl-observe-test-{s}-{d}.sock", .{ tag, pid }) catch unreachable;
        p.address_len = a.len;
        // The token file is in the folder of the test run.
        const t = std.fmt.bufPrint(&p.token, "observe-test-{s}-{d}.token", .{ tag, pid }) catch unreachable;
        p.token_len = t.len;
        return p;
    }

    fn opts(p: *const Paths) observe.Options {
        var token: [32]u8 = undefined;
        for (&token, 0..) |*b, i| b.* = @intCast(i * 7 + 3);
        return .{ .address = p.address[0..p.address_len], .token_path = p.token[0..p.token_len], .token = token, .program = "fake.tcl", .hz = 50 };
    }
};

/// A client: connects, sends `token_line`, and reads lines.
const Client = struct {
    conn: localsock.Conn,
    buf: [64 << 10]u8 = undefined,
    len: usize = 0,

    fn open(p: *const Paths, token: ?[]const u8) !Client {
        var c: Client = .{ .conn = try localsock.connect(p.address[0..p.address_len]) };
        var tb: [80]u8 = undefined;
        const hex = token orelse try localsock.readSecret(p.token[0..p.token_len], &tb);
        var line: [128]u8 = undefined;
        try localsock.writeAll(&c.conn, try std.fmt.bufPrint(&line, "{{\"token\":\"{s}\"}}\n", .{hex}));
        return c;
    }

    /// The next line, or null at the end or after 5 seconds.
    fn next(c: *Client) !?[]const u8 {
        while (std.mem.indexOfScalar(u8, c.buf[0..c.len], '\n') == null) {
            if (!c.conn.wait(5000)) return null;
            const n = try c.conn.read(c.buf[c.len..]);
            if (n == 0) return null;
            c.len += n;
        }
        const end = std.mem.indexOfScalar(u8, c.buf[0..c.len], '\n').?;
        return c.buf[0..end];
    }

    fn consume(c: *Client, line: []const u8) void {
        const n = line.len + 1;
        std.mem.copyForwards(u8, c.buf[0 .. c.len - n], c.buf[n..c.len]);
        c.len -= n;
    }

    fn send(c: *Client, text: []const u8) !void {
        try localsock.writeAll(&c.conn, text);
    }
};

fn host(it: *tcl.Interp) !void {
    try it.init(testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.thread) | @backingInt(tcl.interp.Capability.interp));
}

/// The snapshot as one line for each node, with the fields that do not
/// depend on time: kind, name, parent, memory limit, capabilities. A
/// thread has the name `tid`, since its id depends on the tests before.
fn shape(a: std.mem.Allocator, line: []const u8) ![]u8 {
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
    const nodes = v.object.get("snapshot").?.object.get("nodes").?.array.items;
    var out: std.Io.Writer.Allocating = .init(a);
    for (nodes) |n| {
        const o = n.object;
        const kind = o.get("kind").?.string;
        const name = if (std.mem.eql(u8, kind, "thread")) "tid" else o.get("name").?.string;
        try out.writer.print("{s} {s} parent={d} limit=", .{ kind, name, o.get("parent").?.integer });
        switch (o.get("mem_limit").?) {
            .integer => |x| try out.writer.print("{d}", .{x}),
            else => try out.writer.writeAll("none"),
        }
        try out.writer.writeAll(" caps=");
        for (o.get("caps").?.array.items, 0..) |cap, i| try out.writer.print("{s}{s}", .{ if (i > 0) "," else "", cap.string });
        try out.writer.writeByte('\n');
    }
    return out.written();
}

test "observe: the snapshot of a program with known activity" {
    if (!observe.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    it.mem_limit = 256 << 20;
    const p = Paths.init("snap");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);

    // Main runs a loop of known cost; a child interpreter and a thread
    // run after the start of the service.
    const before = it.compute_limit;
    _ = try it.eval("interp create c; for {set i 0} {$i < 500} {incr i} {}");
    const t = try it.eval("thread::create {thread::wait}");
    _ = try it.eval(try std.fmt.allocPrint(a, "thread::send {s} {{set y 2}}", .{try it.str(t)}));
    s.sample();
    const main_units = before - it.compute_limit;

    var c = try Client.open(&p, null);
    defer c.conn.close();
    const hello = (try c.next()).?;
    try testing.expect(std.mem.startsWith(u8, hello, "{\"hello\":1,\"level\":\"read\","));
    try testing.expect(std.mem.endsWith(u8, hello, ",\"program\":\"fake.tcl\"}"));
    c.consume(hello);
    try c.send("{\"id\":7,\"op\":\"snapshot\"}\n");
    const line = (try c.next()).?;
    try testing.expect(std.mem.startsWith(u8, line, "{\"id\":7,\"snapshot\":{\"protocol\":1,\"program\":\"fake.tcl\","));
    try testing.expectEqualStrings(
        \\interp main parent=0 limit=268435456 caps=interp,thread
        \\child interp2 parent=1 limit=268435456 caps=interp
        \\thread tid parent=0 limit=268435456 caps=interp,thread
        \\
    , try shape(a, line));
    // The units of main are the drop of its compute limit, at least: the
    // sampler may run between the eval and `main_units`.
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
    const main_node = v.object.get("snapshot").?.object.get("nodes").?.array.items[0].object;
    try testing.expectEqual(@as(i64, @intCast(main_units)), main_node.get("units").?.integer);
    try testing.expect(main_node.get("mem").?.integer > 0);
    c.consume(line);

    _ = try it.eval(try std.fmt.allocPrint(a, "thread::release {s}", .{try it.str(t)}));
    _ = try it.eval("interp delete c");
}

test "observe: a wrong token gets no answer, and a bad request an error" {
    if (!observe.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("token");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);

    const zeros: [64]u8 = @splat('0');
    var bad = try Client.open(&p, &zeros);
    defer bad.conn.close();
    try testing.expect(try bad.next() == null);

    var c = try Client.open(&p, null);
    defer c.conn.close();
    c.consume((try c.next()).?);
    try c.send("not json\n{\"id\":2,\"op\":\"eval\"}\n{\"id\":3,\"op\":\"subscribe\",\"topic\":\"traffic\"}\n");
    const l1 = (try c.next()).?;
    try testing.expectEqualStrings("{\"error\":\"bad request\"}", l1);
    c.consume(l1);
    const l2 = (try c.next()).?;
    try testing.expectEqualStrings("{\"id\":2,\"error\":\"unknown op\"}", l2);
    c.consume(l2);
    const l3 = (try c.next()).?;
    try testing.expectEqualStrings("{\"id\":3,\"error\":\"unknown topic\"}", l3);
    c.consume(l3);
}

test "observe: a subscription gives the rows that changed and the ids that ended" {
    if (!observe.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("sub");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);

    var c = try Client.open(&p, null);
    defer c.conn.close();
    c.consume((try c.next()).?);
    try c.send("{\"id\":1,\"op\":\"subscribe\",\"topic\":\"threads\",\"hz\":60}\n");
    const ack = (try c.next()).?;
    try testing.expectEqualStrings("{\"id\":1,\"ok\":true,\"hz\":60}", ack);
    c.consume(ack);
    // The first update has each node.
    const first = (try c.next()).?;
    try testing.expect(std.mem.indexOf(u8, first, "\"name\":\"main\"") != null);
    c.consume(first);
    // A child interpreter comes and goes: a row, then its id in `gone`.
    _ = try it.eval("interp create k");
    var seen_row = false;
    var seen_gone = false;
    var n: usize = 0;
    while (n < 50 and !(seen_row and seen_gone)) : (n += 1) {
        const l = (try c.next()) orelse break;
        if (std.mem.indexOf(u8, l, "\"kind\":\"child\"") != null) {
            seen_row = true;
            _ = try it.eval("interp delete k");
        }
        if (seen_row and std.mem.indexOf(u8, l, "\"gone\":[2]") != null) seen_gone = true;
        c.consume(l);
    }
    try testing.expect(seen_row and seen_gone);
}

test "observe: no script command reaches the service" {
    if (!observe.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("cmd");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);
    try testing.expectEqualStrings("", try it.str(try it.eval("lsearch -all -inline [info commands *] *observe*")));
    try testing.expectError(error.Running, observe.start(testing.allocator, p.opts(), &it));
}

test "observe: the service is off by default, and a child interpreter has no way to it" {
    try testing.expect(tcl.observehook.hooks.load(.acquire) == null);
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expect(tcl.observehook.hooks.load(.acquire) == null);
    try testing.expectEqualStrings("", try it.str(try it.eval("interp create c; c eval {lsearch -all -inline [info commands *] *observe*}")));
    _ = try it.eval("interp delete c");
    if (builtin.cpu.arch.isWasm()) try testing.expect(!observe.supported);
}

test "observe: the folder of the default address must be the user's, with mode 0700" {
    if (!observe.supported or builtin.os.tag == .windows) return error.SkipZigTest;
    const os = tcl.sys.os;
    const darwin = builtin.os.tag.isDarwin();
    const at: i32 = if (darwin) std.c.AT.FDCWD else std.os.linux.AT.FDCWD;
    const rmdir: u32 = if (darwin) std.c.AT.REMOVEDIR else std.os.linux.AT.REMOVEDIR;
    var b1: [96]u8 = undefined;
    var b2: [96]u8 = undefined;
    const open_dir = try std.fmt.bufPrintSentinel(&b1, "/tmp/ztcl-observe-test-open-{d}", .{localsock.pid()}, 0);
    const link = try std.fmt.bufPrintSentinel(&b2, "/tmp/ztcl-observe-test-link-{d}", .{localsock.pid()}, 0);
    _ = os.unlinkat(at, link, 0);
    _ = os.unlinkat(at, open_dir, rmdir);
    defer _ = os.unlinkat(at, open_dir, rmdir);
    defer _ = os.unlinkat(at, link, 0);
    // A folder that another program made with mode 0755.
    _ = os.mkdirat(at, open_dir, 0o700);
    _ = if (darwin) os.fchmodat2(at, open_dir, 0o755, 0) else os.fchmodat(at, open_dir, 0o755);
    try testing.expectError(error.Unsafe, localsock.privateDir(open_dir));
    // A symlink to a folder of mode 0700.
    _ = if (darwin) os.fchmodat2(at, open_dir, 0o700, 0) else os.fchmodat(at, open_dir, 0o700);
    try localsock.privateDir(open_dir);
    _ = os.symlinkat(open_dir, at, link);
    try testing.expectError(error.Unsafe, localsock.privateDir(link));
}

test "observe: after 32 wrong tokens the service serves no new client" {
    if (!observe.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("cap");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);
    const zeros: [64]u8 = @splat('0');
    for (0..32) |_| {
        var bad = try Client.open(&p, &zeros);
        defer bad.conn.close();
        try testing.expect(try bad.next() == null);
    }
    var c = Client.open(&p, null) catch return;
    defer c.conn.close();
    try testing.expect(try c.next() == null);
}

// A module with the import `env tick` and the export `add`, which calls
// `tick` and adds its two arguments, and one page of memory.
const add_mod = "0061736d01000000010a0260027f7f017f600000020c0103656e76047469636b0001030201000503010001071002036164640001066d656d6f72790200" ++
    "0a0b010900100020002001" ++ "6a0b";

/// The first row of a snapshot of `c` whose JSON has `needle`, or null
/// after 100 snapshots. Before each one, `it` runs `script` when it is
/// not null, so it reaches a limit check after a request of the service.
fn rowWith(a: std.mem.Allocator, c: *Client, needle: []const u8, it: ?*tcl.Interp, script: []const u8) !?std.json.ObjectMap {
    var id: usize = 1;
    while (id < 100) : (id += 1) {
        // No data comes, so this waits 20 ms: a sample of the service.
        _ = c.conn.wait(20);
        if (it) |x| _ = try x.eval(script);
        var buf: [64]u8 = undefined;
        try c.send(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"op\":\"snapshot\"}}\n", .{id}));
        const line = (try c.next()) orelse return null;
        defer c.consume(line);
        const v = try std.json.parseFromSliceLeaky(std.json.Value, a, try a.dupe(u8, line), .{});
        for (v.object.get("snapshot").?.object.get("nodes").?.array.items) |n| {
            var out: std.Io.Writer.Allocating = .init(a);
            try std.json.Stringify.value(n, .{}, &out.writer);
            if (std.mem.indexOf(u8, out.written(), needle) != null) return n.object;
        }
    }
    return null;
}

test "observe: the stack of procs of a busy thread, and the instances of WebAssembly" {
    if (!observe.supported or !@import("build_options").mod_wasmrt) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("stack");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);

    // A thread in `spin`, called from `outer`, until main sets a flag.
    const t = try it.str(try it.eval(
        \\tsv::set ctl stop 0
        \\set t [thread::create {
        \\    proc spin {} { while {![tsv::get ctl stop]} {} }
        \\    proc outer {} { spin }
        \\    thread::wait
        \\}]
        \\thread::send -async $t outer
        \\set t
    ));
    // An instance with two calls, and one call to Tcl in each.
    _ = try it.eval("package require ztcl::wasm; set ::ticks 0; set m [ztcl::wasm new [binary decode hex " ++ add_mod ++ "]];" ++
        " set w [ztcl::wasm instantiate $m -imports {env {tick {incr ::ticks}}}];" ++
        " ztcl::wasm call $w add 1 2; ztcl::wasm call $w add 3 4");
    var c = try Client.open(&p, null);
    defer c.conn.close();
    c.consume((try c.next()).?);

    const th = (try rowWith(a, &c, "\"proc\":\"spin\"", null, "")) orelse return error.NoStack;
    try testing.expectEqualStrings("thread", th.get("kind").?.string);
    const stack = th.get("stack").?.array.items;
    try testing.expectEqual(@as(usize, 2), stack.len);
    try testing.expectEqualStrings("spin", stack[0].string);
    try testing.expectEqualStrings("outer", stack[1].string);
    try testing.expectEqual(@as(i64, 2), th.get("depth").?.integer);

    // Main publishes at its next limit check: a short loop makes one.
    const main_row = (try rowWith(a, &c, "\"name\":\"wasm0\"", &it, "for {set i 0} {$i < 2000} {incr i} {}")) orelse return error.NoWasm;
    const inst = main_row.get("wasm").?.array.items[0].object;
    try testing.expectEqualStrings("wasmmod0", inst.get("module").?.string);
    try testing.expectEqual(@as(i64, 1), inst.get("pages").?.integer);
    try testing.expectEqual(@as(i64, 2), inst.get("calls").?.integer);
    try testing.expectEqual(@as(i64, 2), inst.get("host_calls").?.integer);
    try testing.expectEqual(@as(i64, 0), inst.get("traps").?.integer);

    _ = try it.eval(try std.fmt.allocPrint(a, "tsv::set ctl stop 1; thread::release {s}", .{t}));
}

/// What a run of a script gives, with the JIT or not, and with the
/// service on and a thread that asks for the stack with no pause.
const Run = struct { out: []const u8, units: u64, used: usize, peak: usize, gcs: u64 };

const Hammer = struct {
    it: *tcl.Interp,
    done: std.atomic.Value(bool) = .init(false),
    asks: u64 = 0,

    fn loop(h: *Hammer) void {
        while (!h.done.load(.acquire)) {
            tcl.observehook.request(h.it);
            h.asks += 1;
        }
    }
};

fn measure(a: std.mem.Allocator, script: []const u8, jit: bool, observed: bool) !Run {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    if (!jit) it.disableJit();
    var s: ?*observe.Service = null;
    var h: Hammer = .{ .it = &it };
    var th: ?std.Thread = null;
    if (observed) {
        const p = Paths.init("same");
        s = try observe.start(testing.allocator, p.opts(), &it);
        th = try std.Thread.spawn(.{}, Hammer.loop, .{&h});
    }
    defer if (s) |x| observe.stop(x);
    const before = it.compute_limit;
    const out = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(a, "!{s}", .{try it.str(it.result)});
    };
    const run: Run = .{ .out = try a.dupe(u8, out), .units = before - it.compute_limit, .used = it.counter.used, .peak = it.counter.mem_peak, .gcs = it.gcCount() };
    if (th) |t| {
        h.done.store(true, .release);
        t.join();
    }
    return run;
}

// Rule 10 of AGENTS.md with the service on: a request for the stack
// sends the interpreter through `memPoint`, which must change nothing
// that a script or its counts can see.
test "observe: the output, units, memory, and collections are the same with the service on, with and without the JIT" {
    if (!observe.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const scripts = [_][]const u8{
        "proc fib {n} { if {$n < 2} { return $n }; expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]} }; fib 18",
        "proc f {} { set s 0; for {set i 0} {$i < 200000} {incr i} { incr s $i }; return $s }; f",
        "proc f {} { set out {}; for {set i 0} {$i < 50000} {incr i} { append out [format %05d $i] }; string length $out }; f",
        "set d {}; for {set i 0} {$i < 20000} {incr i} { dict set d k$i [list $i $i] }; dict size $d",
        "proc f {} { set l {}; foreach x [lrepeat 30000 abc] { lappend l [string toupper $x] }; llength $l }; f",
        "proc g {n} { if {$n == 0} { error boom }; g [expr {$n - 1}] }; catch {g 300} m; set m",
    };
    for (scripts) |script| {
        for ([_]bool{ true, false }) |jit| {
            const off = try measure(a, script, jit, false);
            const on = try measure(a, script, jit, true);
            errdefer std.debug.print("script: {s}\njit: {}\n", .{ script, jit });
            try testing.expectEqualStrings(off.out, on.out);
            try testing.expectEqual(off.units, on.units);
            try testing.expectEqual(off.used, on.used);
            try testing.expectEqual(off.peak, on.peak);
            try testing.expectEqual(off.gcs, on.gcs);
        }
    }
}

// The service closes a connection with a wrong token after the first
// line, and a connection past the cap at once. Bytes that it did not
// read make the system send a reset in place of the end of the stream,
// and a read of the client must see the end there too.
test "observe: a client sees the end when the service closes with bytes unread" {
    if (!observe.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("reset");
    const s = try observe.start(testing.allocator, p.opts(), &it);
    defer observe.stop(s);
    const zeros: [64]u8 = @splat('0');
    const more: [8192]u8 = @splat('x');
    // A wrong token, then more bytes before the service reads them.
    for (0..4) |_| {
        var bad = try Client.open(&p, &zeros);
        defer bad.conn.close();
        localsock.writeAll(&bad.conn, &more) catch {};
        try testing.expect(try bad.next() == null);
    }
    // The client waits for the close before it writes.
    for (0..4) |_| {
        var bad = try Client.open(&p, &zeros);
        defer bad.conn.close();
        try testing.expect(try bad.next() == null);
        localsock.writeAll(&bad.conn, &more) catch {};
        try testing.expect(try bad.next() == null);
    }
}

test "observe: the section of an embedder is data in the snapshot, with a limit" {
    if (!observe.supported or builtin.os.tag == .windows) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("section");
    var o = p.opts();
    // The token next to the address, where `snapshotOf` reads it.
    o.token_path = try std.fmt.allocPrint(a, "{s}.token", .{p.address[0..p.address_len]});

    // A name must be short, plain, and no field of the snapshot.
    for ([_][]const u8{ "", "nodes", "Ztk", "a-b", "abcdefghijklmnopq" }) |bad| {
        o.section = bad;
        try testing.expectError(error.BadSection, observe.start(testing.allocator, o, &it));
    }
    o.section = "ztk";
    const s = try observe.start(testing.allocator, o, &it);
    defer observe.stop(s);

    // No text yet: no field.
    const env = struct {
        fn f(_: []const u8) ?[]const u8 {
            return null;
        }
    }.f;
    var line = try observe.snapshotOf(a, p.address[0..p.address_len], env);
    try testing.expect(std.mem.indexOf(u8, line, "\"ztk\"") == null);

    // Only a JSON object of at most max_section bytes.
    try s.publish("{\"frames\":3,\"widgets\":12}");
    try testing.expectError(error.NotObject, s.publish("[1]"));
    try testing.expectError(error.NotObject, s.publish("{\"a\":1}, \"nodes\":[]}"));
    try testing.expectError(error.NotObject, s.publish("{\"a\":"));
    // A raw line break would end the line of the snapshot early.
    try testing.expectError(error.NotObject, s.publish("{\"a\":1,\n\"b\":2}"));
    try testing.expectError(error.NotObject, s.publish("{\"a\":1,\r\"b\":2}"));
    const big = try a.alloc(u8, observe.max_section + 1);
    @memset(big, ' ');
    big[0] = '{';
    big[big.len - 1] = '}';
    try testing.expectError(error.TooLong, s.publish(big));
    line = try observe.snapshotOf(a, p.address[0..p.address_len], env);
    try testing.expect(std.mem.endsWith(u8, line, "],\"ztk\":{\"frames\":3,\"widgets\":12}}}"));
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
    try testing.expectEqual(@as(i64, 12), v.object.get("snapshot").?.object.get("ztk").?.object.get("widgets").?.integer);
}

test "observe: a service with no section keeps no text of publish" {
    if (!observe.supported or builtin.os.tag == .windows) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const p = Paths.init("nosection");
    var o = p.opts();
    o.token_path = try std.fmt.allocPrint(arena.allocator(), "{s}.token", .{p.address[0..p.address_len]});
    const s = try observe.start(testing.allocator, o, &it);
    defer observe.stop(s);
    try s.publish("{\"frames\":3}");
    const env = struct {
        fn f(_: []const u8) ?[]const u8 {
            return null;
        }
    }.f;
    const line = try observe.snapshotOf(arena.allocator(), p.address[0..p.address_len], env);
    try testing.expect(std.mem.endsWith(u8, line, "]}}"));
}
