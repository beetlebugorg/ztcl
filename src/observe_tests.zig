//! Tests of the observe service (`observe.zig`): a program with known
//! activity gives a known snapshot, a wrong token gets no answer, a
//! subscription gives the rows that changed, and no script command
//! reaches the service.
//!
//! Copyright (c) 2026 Jeremy Collins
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
        \\interp main parent=0 limit=268435456 caps=interp,clock,thread
        \\child interp2 parent=1 limit=268435456 caps=interp,clock
        \\thread tid parent=0 limit=268435456 caps=interp,clock,thread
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

/// Waits 50 ms, so the service sends its updates. Linux and Windows have
/// the sleep of the `ztcl` program; macOS has no poll of a null list, so it
/// uses nanosleep.
fn nap() void {
    if (@import("builtin").os.tag != .macos) return tcl.proc.sleepMs(50);
    const ts: std.c.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };
    _ = std.c.nanosleep(&ts, null);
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
    // The child changes after its first row, so the socket can hold more
    // than one update with its row before the test reads them, as on a slow
    // machine that samples it in the middle of `interp create`.
    _ = try it.eval("interp create k");
    nap();
    _ = try it.eval("k eval {set x [string repeat a 100000]}");
    nap();
    var seen_row = false;
    var seen_gone = false;
    var n: usize = 0;
    while (n < 50 and !(seen_row and seen_gone)) : (n += 1) {
        const l = (try c.next()) orelse break;
        if (!seen_row and std.mem.indexOf(u8, l, "\"kind\":\"child\"") != null) {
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

/// Writes zeros to 640 KB of the stack below the caller. The collector
/// reads each word of the stack that can be an address, so an old word in
/// a part that a frame does not set can keep a block. With the same words
/// before each run, the counts of two runs are comparable.
noinline fn clearStack(depth: usize) usize {
    var b: [4096]usize = undefined;
    for (&b) |*x| @as(*volatile usize, x).* = 0;
    return if (depth == 0) b[0] else clearStack(depth - 1) + b[1];
}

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
            errdefer std.debug.print("script: {s}\njit: {}\n", .{ script, jit });
            // The addresses of a process are random, so in some runs an old
            // word of the stack is the address of a block, and the
            // collector keeps the block. It happens with the service off
            // too. So the memory of one pair of five must be the same.
            var off: Run = undefined;
            var on: Run = undefined;
            for (0..5) |_| {
                _ = clearStack(20);
                off = try measure(a, script, jit, false);
                _ = clearStack(20);
                on = try measure(a, script, jit, true);
                try testing.expectEqualStrings(off.out, on.out);
                try testing.expectEqual(off.units, on.units);
                if (off.used == on.used and off.peak == on.peak and off.gcs == on.gcs) break;
            }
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
    // A raw line break ends the line of the snapshot early.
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

/// The folder of the environment of the client tests: LOCALAPPDATA on
/// Windows and XDG_RUNTIME_DIR elsewhere.
var test_env_dir: []const u8 = ".";

fn testEnv(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "LOCALAPPDATA") or std.mem.eql(u8, name, "XDG_RUNTIME_DIR")) return test_env_dir;
    return null;
}

/// A fake service: it accepts one client, reads its first line, and
/// sends `reply`.
const Fake = struct {
    l: localsock.Listener,
    reply: []const u8,
    thread: ?std.Thread = null,

    fn run(f: *Fake) void {
        var c = (f.l.accept(5000) catch return) orelse return;
        defer c.close();
        var buf: [512]u8 = undefined;
        var n: usize = 0;
        while (std.mem.indexOfScalar(u8, buf[0..n], '\n') == null) {
            if (!c.wait(5000) or n == buf.len) return;
            const k = c.read(buf[n..]) catch return;
            if (k == 0) return;
            n += k;
        }
        localsock.writeAll(&c, f.reply) catch return;
        _ = c.wait(5000);
    }
};

/// The snapshot of a fake service at the address of `p` that sends
/// `reply` after the token.
fn fakeSnapshot(a: std.mem.Allocator, p: *const Paths, reply: []const u8) observe.ClientError![]u8 {
    const addr = p.address[0..p.address_len];
    const f = try a.create(Fake);
    f.* = .{ .l = localsock.Listener.open(addr) catch return error.NoService, .reply = reply };
    defer f.l.close();
    const token_path = try observe.tokenPath(a, addr, testEnv);
    localsock.writeSecret(token_path, "abc") catch return error.NoService;
    defer localsock.remove(token_path);
    f.thread = std.Thread.spawn(.{}, Fake.run, .{f}) catch return error.NoService;
    defer f.thread.?.join();
    return observe.snapshotOf(a, addr, testEnv);
}

test "observe: a client cleans the codes of a terminal from a fake service" {
    if (!observe.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Paths.init("fake-esc");
    const line = try fakeSnapshot(a, &p, "{\"hello\":1,\"program\":\"x\"}\n" ++
        "{\"id\":1,\"snapshot\":{\"protocol\":1,\"program\":\"\\u001b]0;owned\\u0007app\",\"pid\":1,\"nodes\":[{\"id\":1,\"kind\":\"interp\",\"name\":\"\\u001b[31mred\",\"state\":\"busy\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":null,\"proc\":\"p\xc2\x9b2J\",\"line\":3,\"wasm\":[]}]}}\n");
    var out: std.Io.Writer.Allocating = .init(a);
    try tcl.topcmd.table(a, &out.writer, line);
    for (out.written()) |c| try testing.expect(c == '\n' or (c >= 0x20 and c != 0x7f));
    try testing.expect(std.mem.indexOf(u8, out.written(), "\xc2\x9b") == null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "[31mred") != null);
    const json = try tcl.topcmd.safeJson(a, line);
    try testing.expect(std.mem.indexOf(u8, json, "\\u009b2J") != null);
    for (json) |c| try testing.expect(c >= 0x20 and c != 0x7f);
}

test "observe: a fake service with a bad reply gives a protocol error" {
    if (!observe.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Paths.init("fake-bad");
    // No hello.
    try testing.expectError(error.Protocol, fakeSnapshot(a, &p, "{\"snapshot\":{}}\n{}\n"));
    // A snapshot that is no object, then the table of a reply with a
    // field of another type.
    const line = try fakeSnapshot(a, &p, "{\"hello\":1}\n{\"snapshot\":{\"program\":7,\"pid\":1,\"protocol\":1,\"nodes\":[]}}\n");
    var out: std.Io.Writer.Allocating = .init(a);
    try testing.expectError(error.Protocol, tcl.topcmd.table(a, &out.writer, line));
}

test "observe: a reply with no end of line past the limit is a protocol error" {
    if (!observe.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Paths.init("fake-long");
    const long = try a.alloc(u8, observe.max_reply + (1 << 20));
    @memset(long, 'x');
    const reply = try std.mem.concat(a, u8, &.{ "{\"hello\":1}\n", long });
    try testing.expectError(error.Protocol, fakeSnapshot(a, &p, reply));
}

test "observe: a client checks the folder of a default address before it reads the token" {
    if (!observe.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A folder of the environment where the folder `ztcl` of the default
    // address is a file: on Windows the folder of the token, elsewhere
    // the folder of the socket.
    const base = try std.fmt.allocPrint(a, "{s}ztcl-observe-test-env-{d}", .{ if (builtin.os.tag == .windows) "" else "/tmp/", localsock.pid() });
    test_env_dir = base;
    defer test_env_dir = ".";
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, base) catch {};
    try cwd.createDirPath(io, base);
    defer cwd.deleteTree(io, base) catch {};
    const ztcl_dir = try std.fs.path.join(a, &.{ base, "ztcl" });
    try cwd.writeFile(io, .{ .sub_path = ztcl_dir, .data = "not a folder" });
    const addr = try observe.defaultAddress(a, 4242, testEnv);
    try testing.expectError(error.Unsafe, observe.snapshotOf(a, addr, testEnv));
    // An address of the person's choice has no check of its folder.
    try observe.checkAddress(a, "/tmp/elsewhere/observe-4242.sock", testEnv);
    try observe.checkAddress(a, "\\\\.\\pipe\\my-service", testEnv);
    // On Linux and macOS, a folder of mode 0755.
    if (builtin.os.tag != .windows) {
        try cwd.deleteFile(io, ztcl_dir);
        try cwd.createDirPath(io, ztcl_dir);
        const os = tcl.sys.os;
        const darwin = builtin.os.tag.isDarwin();
        const at: i32 = if (darwin) std.c.AT.FDCWD else std.os.linux.AT.FDCWD;
        const z = try a.dupeSentinel(u8, ztcl_dir, 0);
        _ = if (darwin) os.fchmodat2(at, z, 0o755, 0) else os.fchmodat(at, z, 0o755);
        try testing.expectError(error.Unsafe, observe.snapshotOf(a, addr, testEnv));
        _ = if (darwin) os.fchmodat2(at, z, 0o700, 0) else os.fchmodat(at, z, 0o700);
        // The folder of the user passes the check, and no service is there.
        try testing.expectError(error.NoService, observe.snapshotOf(a, addr, testEnv));
    }
}
