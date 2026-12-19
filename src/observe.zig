//! The observe service: a read-only view of the interpreters of a
//! running program for `ztcl top` (docs/dev/observe.md, stage 1).
//!
//! An embedder starts it (the `ztcl` program with `--observe`); no script
//! command reaches it. `start` sets the hooks of `observehook.zig`, so
//! each interpreter that starts or ends after it adds or removes a node
//! of the registry. The registry holds the interpreter of each node and
//! the counts of the sampler.
//!
//! One thread of the service accepts clients on a local socket
//! (`localsock.zig`) and samples the counters at `hz`: under the lock
//! of the registry it reads `compute_limit` of each interpreter with an
//! atomic load, and adds the drop since the last sample to the units of
//! the node. A rise of the limit (a refill of the embedder) adds
//! nothing. The interpreters run with no hook on the path of a command;
//! they wait for the lock only to start or to end.
//!
//! Each client has a thread. Its first line must be
//! `{"token":"HEX"}`, with the token of the file next to the socket;
//! another first line closes the connection. The service answers
//! `{"hello":1,...}`, then one JSON object on a line for each request:
//! `snapshot` gives each node, and `subscribe` to the topic `threads`
//! gives the rows that changed at the rate of the client, with the ids
//! of the nodes that ended. A slow client only gets fewer updates: the
//! program never waits for a client.
//!
//! An embedder can add a section of its own to the snapshot, such as the
//! frames of ztk: it names the section in `Options.section`, and its
//! thread calls `publish` with a JSON object of at most `max_section`
//! bytes and no raw line break. The service copies the text under a lock of its own and writes
//! it into each snapshot as the field of that name. The service calls
//! no code of the embedder and runs no script, and no request of a client
//! reaches the embedder. With no name, `publish` keeps no text.
//!
//! `snapshotOf` is the client side: it connects to a service, sends the
//! token from the file next to the address, and gives the line of one
//! snapshot. `ztcl top` and the panel of ztk use it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Interp = @import("interp/interp.zig").Interp;
const caps = @import("caps.zig");
const hook = @import("observehook.zig");
const localsock = @import("localsock.zig");
const thread_mod = @import("thread.zig");
const meter = @import("meter.zig");

const build_on = !@hasDecl(@import("build_options"), "observe") or @import("build_options").observe;
pub const supported = build_on and localsock.supported and thread_mod.supported;

/// The version of the protocol: the `hello` of the service.
pub const protocol = 1;
/// The most clients at once.
const max_clients = 8;
/// The longest line of a request.
const max_line = 16 << 10;
/// The wrong tokens after which the service serves no new client. Each
/// connection has one try, and a client has 5 s to send it.
const max_failed = 32;

pub const Error = localsock.Error || error{ Running, Unsupported, BadSection } || std.Thread.SpawnError;

pub const Options = struct {
    /// The path of the socket, or the name of the pipe on Windows.
    address: []const u8,
    /// The file of the token.
    token_path: []const u8,
    /// A folder that `start` makes with mode 0700, or checks: of the
    /// user, no symlink, mode 0700. The `ztcl` program gives the folder of the
    /// default address; an address of the person's choice has none.
    dir: ?[]const u8 = null,
    /// Random bytes of the embedder. The file holds them in hex.
    token: [32]u8,
    /// The name of the program in `hello` and in the snapshot.
    program: []const u8,
    /// The samples each second, 1 to 60.
    hz: u32 = 10,
    /// The name of the section of the embedder in the snapshot: 1 to 16
    /// of a-z, 0-9, and _, and no field of the snapshot. Null: no section.
    section: ?[]const u8 = null,
};

/// The longest text of the section of an embedder.
pub const max_section = 16 << 10;

/// The file of the token of a service at `address`.
pub fn tokenPath(a: Allocator, address: []const u8, env: *const fn ([]const u8) ?[]const u8) Allocator.Error![]u8 {
    if (builtin.os.tag != .windows) return std.fmt.allocPrint(a, "{s}.token", .{address});
    const base = std.fs.path.basenameWindows(address);
    const dir = env("LOCALAPPDATA") orelse env("TEMP") orelse ".";
    return std.fmt.allocPrint(a, "{s}\\ztcl\\{s}.token", .{ dir, base });
}

/// The address of the service of the process `pid` when the flag names
/// none: `$XDG_RUNTIME_DIR/ztcl/observe-PID.sock`, or a folder of the
/// user in the temporary folder, or `\\.\pipe\ztcl-observe-PID`.
pub fn defaultAddress(a: Allocator, pid: u32, env: *const fn ([]const u8) ?[]const u8) Allocator.Error![]u8 {
    if (comptime !localsock.supported) return a.dupe(u8, "");
    if (builtin.os.tag == .windows) return std.fmt.allocPrint(a, "\\\\.\\pipe\\ztcl-observe-{d}", .{pid});
    if (env("XDG_RUNTIME_DIR")) |d| if (d.len > 0) return std.fmt.allocPrint(a, "{s}/ztcl/observe-{d}.sock", .{ d, pid });
    const tmp = env("TMPDIR") orelse "/tmp";
    const uid = @import("sys.zig").os.getuid();
    return std.fmt.allocPrint(a, "{s}/ztcl-{d}/observe-{d}.sock", .{ std.mem.trimEnd(u8, tmp, "/"), uid, pid });
}

const Node = struct {
    it: *Interp,
    id: u32,
    /// `compute_limit` at the last sample.
    left: u64,
    units: u64 = 0,
    /// Units each second over the last sample.
    rate: u64 = 0,
};

const Slot = struct {
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(true),
};

pub const Service = struct {
    gpa: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    next_id: u32 = 1,
    main: *Interp,
    /// The socket of the clients, or null in push mode (`startPush`).
    listener: ?localsock.Listener = null,
    stopping: std.atomic.Value(bool) = .init(false),
    /// The count of wrong tokens.
    failed: std.atomic.Value(u32) = .init(0),
    thread: ?std.Thread = null,
    slots: [max_clients]Slot = @splat(.{}),
    start_ns: u64,
    last_ns: u64,
    hz: u32,
    pid: u32,
    token_hex: [64]u8,
    program: []u8,
    token_path: []u8,
    /// The name of the section of the embedder, or empty.
    section_name: []u8 = &.{},
    /// The last text of `publish`. Under `section_lock`.
    section_buf: [max_section]u8 = undefined,
    section_len: usize = 0,
    section_lock: thread_mod.Lock = .{},

    /// Sets the section of the embedder to `json`, a JSON object. A
    /// service with no section name keeps no text. Any thread can call it.
    pub fn publish(s: *Service, json: []const u8) error{ TooLong, NotObject }!void {
        if (s.section_name.len == 0) return;
        if (json.len > max_section) return error.TooLong;
        if (json.len < 2 or json[0] != '{' or json[json.len - 1] != '}') return error.NotObject;
        // The protocol is one object on each line: no raw line break,
        // also where JSON allows one between two tokens.
        if (std.mem.indexOfAny(u8, json, "\r\n") != null) return error.NotObject;
        // The check needs memory only for the nesting, one bit for each
        // level: a fixed buffer, so a publish allocates no memory.
        var mem: [4096]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&mem);
        if (!(std.json.validate(fba.allocator(), json) catch false)) return error.NotObject;
        s.section_lock.lock();
        defer s.section_lock.unlock();
        @memcpy(s.section_buf[0..json.len], json);
        s.section_len = json.len;
    }

    fn addLocked(s: *Service, it: *Interp) void {
        for (s.nodes.items) |n| if (n.it == it) return;
        s.nodes.append(s.gpa, .{ .it = it, .id = s.next_id, .left = @atomicLoad(u64, &it.compute_limit, .monotonic) }) catch return;
        s.next_id += 1;
    }

    /// Adds the drop of the compute limit of each node since the last
    /// sample.
    pub fn sample(s: *Service) void {
        reg_lock.lock();
        defer reg_lock.unlock();
        const now = nowNs();
        const dt = @max(now -| s.last_ns, 1);
        s.last_ns = now;
        for (s.nodes.items) |*n| {
            const left = @atomicLoad(u64, &n.it.compute_limit, .monotonic);
            const d = if (left <= n.left) n.left - left else 0;
            n.units +|= d;
            n.rate = @intCast(@min(@as(u128, d) * std.time.ns_per_s / dt, std.math.maxInt(u64)));
            n.left = left;
            // The stack and the instances for the next sample.
            hook.request(n.it);
        }
    }

    fn ms(s: *const Service) u64 {
        return (nowNs() -| s.start_ns) / std.time.ns_per_ms;
    }

    fn loop(s: *Service) void {
        const tick = std.time.ns_per_s / s.hz;
        var next = nowNs() + tick;
        while (!s.stopping.load(.acquire)) {
            const now = nowNs();
            if (now >= next) {
                s.sample();
                next = now + tick;
            }
            const wait: i32 = @intCast(@max((next -| nowNs()) / std.time.ns_per_ms, 1));
            var conn = (s.listener.?.accept(wait) catch null) orelse continue;
            if (s.failed.load(.monotonic) >= max_failed or !s.startClient(conn)) conn.close();
        }
    }

    fn startClient(s: *Service, conn: localsock.Conn) bool {
        for (&s.slots) |*slot| {
            if (!slot.done.load(.acquire)) continue;
            if (slot.thread) |t| t.join();
            slot.thread = null;
            slot.done.store(false, .release);
            slot.thread = std.Thread.spawn(.{ .allocator = s.gpa, .stack_size = @import("sys.zig").small_stack }, clientMain, .{ s, conn, slot }) catch {
                slot.done.store(true, .release);
                return false;
            };
            return true;
        }
        return false;
    }

    /// Writes the row of `n`. The caller holds the lock.
    fn row(s: *Service, w: *std.Io.Writer, n: *const Node) std.Io.Writer.Error!void {
        const it = n.it;
        var kind: []const u8 = "interp";
        var name_buf: [32]u8 = undefined;
        var name: []const u8 = "";
        var parent: u32 = 0;
        const worker = @atomicLoad(?*thread_mod.Worker, &it.worker, .monotonic);
        if (it == s.main) {
            name = "main";
        } else if (it.parent) |p| {
            kind = "child";
            for (s.nodes.items) |o| if (o.it == p) {
                parent = o.id;
            };
            name = std.fmt.bufPrint(&name_buf, "interp{d}", .{n.id}) catch "";
        } else if (worker) |wk| {
            if (wk.is_main) name = "main" else {
                kind = "thread";
                name = wk.name(&name_buf);
            }
        } else name = std.fmt.bufPrint(&name_buf, "interp{d}", .{n.id}) catch "";
        const used = @atomicLoad(usize, &it.counter.used, .monotonic);
        const peak = @atomicLoad(usize, &it.counter.mem_peak, .monotonic);
        const limit = @atomicLoad(usize, &it.mem_limit, .monotonic);
        try w.print("{{\"id\":{d},\"kind\":\"{s}\",\"name\":", .{ n.id, kind });
        try jsonStr(w, name);
        try w.print(",\"parent\":{d},\"state\":\"{s}\",\"units\":{d},\"units_s\":{d},\"mem\":{d},\"mem_peak\":{d},\"mem_limit\":", .{ parent, if (n.rate > 0) "busy" else "idle", n.units, n.rate, used, @max(peak, used) });
        if (limit == std.math.maxInt(usize)) try w.writeAll("null") else try w.print("{d}", .{limit});
        // The collections of the heap of the interpreter; a child shares
        // the heap of its root.
        try w.print(",\"gcs\":{d}", .{@atomicLoad(u64, &it.heap.collections, .monotonic)});
        try w.writeAll(",\"caps\":[");
        const bits = @atomicLoad(u64, &it.capabilities, .monotonic);
        var first = true;
        const info = @typeInfo(caps.Capability).@"enum";
        inline for (info.field_names, info.field_values) |cap, val| {
            if (bits & val != 0) {
                try w.print("{s}\"{s}\"", .{ if (first) "" else ",", cap });
                first = false;
            }
        }
        try w.writeByte(']');
        try stackAndWasm(w, it);
        try w.writeByte('}');
    }

    /// The fields of the last text that `it` published: `proc`, `line`,
    /// `depth`, `stack` (innermost first), and `wasm`, one object for
    /// each instance.
    fn stackAndWasm(w: *std.Io.Writer, it: *const Interp) std.Io.Writer.Error!void {
        var c: hook.Copy = .{};
        if (!hook.read(it, &c)) c = .{};
        var names = std.mem.tokenizeScalar(u8, c.stackText(), '\n');
        const top = names.peek() orelse "";
        try w.writeAll(",\"proc\":");
        try jsonStr(w, top);
        try w.print(",\"line\":{d},\"depth\":{d},\"stack\":[", .{ if (top.len > 0) c.line else 0, c.depth });
        var k: usize = 0;
        while (names.next()) |name| : (k += 1) {
            if (k > 0) try w.writeByte(',');
            try jsonStr(w, name);
        }
        try w.writeAll("],\"wasm\":[");
        var lines = std.mem.tokenizeScalar(u8, c.wasmText(), '\n');
        k = 0;
        while (lines.next()) |line| : (k += 1) {
            var f = std.mem.splitScalar(u8, line, '\t');
            const keys = [_][]const u8{ "name", "module", "pages", "max_pages", "calls", "host_calls", "traps", "engine" };
            if (k > 0) try w.writeByte(',');
            try w.writeByte('{');
            for (keys, 0..) |key, j| {
                const v = f.next() orelse "";
                try w.print("{s}\"{s}\":", .{ if (j > 0) "," else "", key });
                const text = j < 2 or j == 7;
                if (text) try jsonStr(w, v) else try w.writeAll(if (v.len > 0) v else "0");
            }
            try w.writeByte('}');
        }
        try w.writeByte(']');
    }

    fn snapshot(s: *Service, w: *std.Io.Writer, id: i64) std.Io.Writer.Error!void {
        reg_lock.lock();
        defer reg_lock.unlock();
        try w.print("{{\"id\":{d},\"snapshot\":{{\"protocol\":{d},\"program\":", .{ id, protocol });
        try jsonStr(w, s.program);
        try w.print(",\"pid\":{d},\"t\":{d},\"hz\":{d},\"nodes\":[", .{ s.pid, s.ms(), s.hz });
        for (s.nodes.items, 0..) |*n, i| {
            if (i > 0) try w.writeByte(',');
            try s.row(w, n);
        }
        try w.writeByte(']');
        if (s.section_name.len > 0) {
            s.section_lock.lock();
            defer s.section_lock.unlock();
            if (s.section_len > 0) try w.print(",\"{s}\":{s}", .{ s.section_name, s.section_buf[0..s.section_len] });
        }
        try w.writeAll("}}\n");
    }
};

/// A JSON string of `text`: each C0 control, DEL, and C1 control as an
/// escape, and U+FFFD for a byte that is not UTF-8, so the line is valid
/// JSON with no raw control code for the terminal of a client.
fn jsonStr(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c < 0x80) {
            switch (c) {
                '"' => try w.writeAll("\\\""),
                '\\' => try w.writeAll("\\\\"),
                '\n' => try w.writeAll("\\n"),
                '\r' => try w.writeAll("\\r"),
                '\t' => try w.writeAll("\\t"),
                0...8, 11, 12, 14...0x1f, 0x7f => try w.print("\\u{x:0>4}", .{c}),
                else => try w.writeByte(c),
            }
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(c) catch 0;
        const cp: ?u21 = if (len > 0 and i + len <= text.len) std.unicode.utf8Decode(text[i..][0..len]) catch null else null;
        if (cp) |u| {
            if (u <= 0x9f) try w.print("\\u{x:0>4}", .{u}) else try w.writeAll(text[i..][0..len]);
            i += len;
        } else {
            try w.writeAll("\\ufffd");
            i += 1;
        }
    }
    try w.writeByte('"');
}

test "observe: a string of the service is JSON with no control code" {
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try jsonStr(&w, "a\x1b[2J\x7f\xc2\x9b\xe2\x82\xac\xff\"");
    try std.testing.expectEqualStrings("\"a\\u001b[2J\\u007f\\u009b\xe2\x82\xac\\ufffd\\\"\"", w.buffered());
}

/// The state of one client: its line buffer and its subscription.
const Client = struct {
    s: *Service,
    conn: localsock.Conn,
    buf: [max_line]u8 = undefined,
    len: usize = 0,
    /// The interval of the subscription in ns, or 0.
    every: u64 = 0,
    next: u64 = 0,
    /// A hash of the last row sent for each node id.
    sent: std.AutoHashMapUnmanaged(u32, u64) = .empty,

    fn send(c: *Client, bytes: []const u8) bool {
        localsock.writeAll(&c.conn, bytes) catch return false;
        return true;
    }

    /// The next complete line, or null. Waits at most `ms`.
    fn line(c: *Client, ms: i32) error{Closed}!?[]const u8 {
        if (std.mem.indexOfScalar(u8, c.buf[0..c.len], '\n') == null) {
            if (!c.conn.wait(ms)) return null;
            if (c.len == c.buf.len) return error.Closed;
            const n = c.conn.read(c.buf[c.len..]) catch return error.Closed;
            if (n == 0) return error.Closed;
            c.len += n;
        }
        const end = std.mem.indexOfScalar(u8, c.buf[0..c.len], '\n') orelse return null;
        return c.buf[0..end];
    }

    fn consume(c: *Client, n: usize) void {
        std.mem.copyForwards(u8, c.buf[0 .. c.len - n - 1], c.buf[n + 1 .. c.len]);
        c.len -= n + 1;
    }

    fn checkToken(c: *Client) bool {
        const l = (c.line(5000) catch return false) orelse return false;
        defer c.consume(l.len);
        var fba_buf: [1024]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&fba_buf);
        const v = std.json.parseFromSliceLeaky(std.json.Value, fba.allocator(), l, .{}) catch return false;
        if (v != .object) return false;
        const t = v.object.get("token") orelse return false;
        if (t != .string or t.string.len != c.s.token_hex.len) return false;
        var diff: u8 = 0;
        for (t.string, c.s.token_hex) |a, b| diff |= a ^ b;
        return diff == 0;
    }

    fn reply(c: *Client, out: *std.Io.Writer.Allocating, l: []const u8) bool {
        out.clearRetainingCapacity();
        const w = &out.writer;
        var arena: std.heap.ArenaAllocator = .init(c.s.gpa);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), l, .{}) catch {
            w.writeAll("{\"error\":\"bad request\"}\n") catch return false;
            return c.send(out.written());
        };
        const obj = if (v == .object) v.object else {
            w.writeAll("{\"error\":\"bad request\"}\n") catch return false;
            return c.send(out.written());
        };
        const id: i64 = if (obj.get("id")) |x| (if (x == .integer) x.integer else 0) else 0;
        const op = if (obj.get("op")) |x| (if (x == .string) x.string else "") else "";
        if (std.mem.eql(u8, op, "snapshot")) {
            c.s.snapshot(w, id) catch return false;
        } else if (std.mem.eql(u8, op, "subscribe") or std.mem.eql(u8, op, "unsubscribe")) {
            const topic = if (obj.get("topic")) |x| (if (x == .string) x.string else "") else "";
            if (!std.mem.eql(u8, topic, "threads")) {
                w.print("{{\"id\":{d},\"error\":\"unknown topic\"}}\n", .{id}) catch return false;
            } else if (op[0] == 'u') {
                c.every = 0;
                c.sent.clearRetainingCapacity();
                w.print("{{\"id\":{d},\"ok\":true}}\n", .{id}) catch return false;
            } else {
                const hz: u64 = if (obj.get("hz")) |x| (if (x == .integer) @intCast(std.math.clamp(x.integer, 1, 60)) else c.s.hz) else c.s.hz;
                c.every = std.time.ns_per_s / hz;
                c.next = 0;
                c.sent.clearRetainingCapacity();
                w.print("{{\"id\":{d},\"ok\":true,\"hz\":{d}}}\n", .{ id, hz }) catch return false;
            }
        } else {
            w.print("{{\"id\":{d},\"error\":\"unknown op\"}}\n", .{id}) catch return false;
        }
        return c.send(out.written());
    }

    /// Sends the rows that changed since the last update, and the ids of
    /// the nodes that ended.
    fn update(c: *Client, out: *std.Io.Writer.Allocating, scratch: *std.Io.Writer.Allocating) bool {
        const s = c.s;
        out.clearRetainingCapacity();
        const w = &out.writer;
        var changed: usize = 0;
        var gone: std.ArrayList(u32) = .empty;
        defer gone.deinit(s.gpa);
        {
            reg_lock.lock();
            defer reg_lock.unlock();
            w.print("{{\"topic\":\"threads\",\"t\":{d},\"nodes\":[", .{s.ms()}) catch return false;
            for (s.nodes.items) |*n| {
                scratch.clearRetainingCapacity();
                s.row(&scratch.writer, n) catch return false;
                const h = std.hash.Wyhash.hash(0, scratch.written());
                const e = c.sent.getOrPut(s.gpa, n.id) catch return false;
                if (e.found_existing and e.value_ptr.* == h) continue;
                e.value_ptr.* = h;
                if (changed > 0) w.writeByte(',') catch return false;
                w.writeAll(scratch.written()) catch return false;
                changed += 1;
            }
            var ids = c.sent.keyIterator();
            while (ids.next()) |k| {
                const live = for (s.nodes.items) |n| {
                    if (n.id == k.*) break true;
                } else false;
                if (!live) gone.append(s.gpa, k.*) catch return false;
            }
        }
        for (gone.items) |k| _ = c.sent.remove(k);
        if (changed == 0 and gone.items.len == 0) return true;
        w.writeAll("],\"gone\":[") catch return false;
        for (gone.items, 0..) |k, i| w.print("{s}{d}", .{ if (i > 0) "," else "", k }) catch return false;
        w.writeAll("]}\n") catch return false;
        return c.send(out.written());
    }
};

fn clientMain(s: *Service, conn: localsock.Conn, slot: *Slot) void {
    defer slot.done.store(true, .release);
    const c = s.gpa.create(Client) catch {
        var cn = conn;
        cn.close();
        return;
    };
    c.* = .{ .s = s, .conn = conn };
    defer {
        c.conn.close();
        c.sent.deinit(s.gpa);
        s.gpa.destroy(c);
    }
    if (!c.checkToken()) {
        _ = s.failed.fetchAdd(1, .monotonic);
        return;
    }
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    var scratch: std.Io.Writer.Allocating = .init(s.gpa);
    defer scratch.deinit();
    out.writer.print("{{\"hello\":{d},\"level\":\"read\",\"pid\":{d},\"program\":", .{ protocol, s.pid }) catch return;
    jsonStr(&out.writer, s.program) catch return;
    out.writer.writeAll("}\n") catch return;
    if (!c.send(out.written())) return;
    while (!s.stopping.load(.acquire)) {
        const now = nowNs();
        if (c.every != 0 and now >= c.next) {
            if (!c.update(&out, &scratch)) return;
            c.next = now + c.every;
        }
        // A short wait, so `stop` ends a client in 20 ms at most.
        var wait: i32 = 20;
        if (c.every != 0) wait = @intCast(@min(@max((c.next -| nowNs()) / std.time.ns_per_ms, 1), 20));
        const l = (c.line(wait) catch return) orelse continue;
        const n = l.len;
        const ok = c.reply(&out, std.mem.trimEnd(u8, l, "\r"));
        c.consume(n);
        if (!ok) return;
    }
}

/// The lock of the registry and of `running`. It is static, so a hook
/// that loaded the table before `stop` finds `running` null.
var reg_lock: thread_mod.Lock = .{};
var running: ?*Service = null;

const table: hook.Hooks = .{ .ctx = @ptrCast(&reg_lock), .add = hookAdd, .remove = hookRemove };

fn hookAdd(_: *anyopaque, it: *Interp) void {
    reg_lock.lock();
    defer reg_lock.unlock();
    if (running) |s| s.addLocked(it);
}

fn hookRemove(_: *anyopaque, it: *Interp) void {
    reg_lock.lock();
    defer reg_lock.unlock();
    const s = running orelse return;
    for (s.nodes.items, 0..) |n, i| if (n.it == it) {
        _ = s.nodes.orderedRemove(i);
        return;
    };
}

/// The clock of the service: the monotonic clock of the host, or the
/// clock of a board in push mode (`clock_hook`, in nanoseconds).
pub var clock_hook: ?*const fn () u64 = null;

fn nowNs() u64 {
    if (clock_hook) |f| return f();
    return meter.monoNs();
}

/// True when this build has the service in push mode: no socket and no
/// thread, as on a board (`startPush`).
pub const push_supported = build_on;

/// The options of push mode.
pub const PushOptions = struct {
    program: []const u8,
    section: ?[]const u8 = null,
    hz: u32 = 4,
    pid: u32 = 1,
};

/// Starts the service in push mode, for a target with no local socket and
/// no thread, such as a board. The registry and the hooks are as with
/// `start`, but no client connects: the embedder calls `sample`, then
/// `snapshotLine`, and sends the line on its own transport, where a relay
/// serves the clients of the panel. The line has the id 0; the relay puts
/// the id of each request in its place.
pub fn startPush(gpa: Allocator, opts: PushOptions, main: *Interp) (Allocator.Error || error{ Running, BadSection })!*Service {
    if (opts.section) |name| if (!validSection(name)) return error.BadSection;
    if (@atomicLoad(?*Service, &running, .acquire) != null) return error.Running;
    const s = try gpa.create(Service);
    errdefer gpa.destroy(s);
    const now = nowNs();
    s.* = .{
        .gpa = gpa,
        .main = main,
        .start_ns = now,
        .last_ns = now,
        .hz = std.math.clamp(opts.hz, 1, 60),
        .pid = opts.pid,
        .token_hex = @splat('0'),
        .program = &.{},
        .token_path = &.{},
    };
    s.program = try gpa.dupe(u8, opts.program);
    errdefer gpa.free(s.program);
    if (opts.section) |name| s.section_name = try gpa.dupe(u8, name);
    {
        reg_lock.lock();
        defer reg_lock.unlock();
        s.addLocked(main);
        for (main.kids.items) |k| s.addLocked(k);
        running = s;
    }
    hook.hooks.store(&table, .release);
    return s;
}

/// Writes one snapshot line, with the id 0, for push mode.
pub fn snapshotLine(s: *Service, w: *std.Io.Writer) std.Io.Writer.Error!void {
    return s.snapshot(w, 0);
}

/// Starts the service: writes the token file, listens at the address,
/// and adds `main` and its child interpreters to the registry. One
/// service runs in a process.
pub fn start(gpa: Allocator, opts: Options, main: *Interp) Error!*Service {
    if (comptime !supported) return error.Unsupported;
    if (opts.section) |name| if (!validSection(name)) return error.BadSection;
    if (@atomicLoad(?*Service, &running, .acquire) != null) return error.Running;
    if (opts.dir) |d| try localsock.privateDir(d);
    const s = try gpa.create(Service);
    errdefer gpa.destroy(s);
    const hex = std.fmt.bytesToHex(opts.token, .lower);
    try localsock.writeSecret(opts.token_path, &hex);
    errdefer localsock.remove(opts.token_path);
    const now = nowNs();
    s.* = .{
        .gpa = gpa,
        .main = main,
        .listener = try localsock.Listener.open(opts.address),
        .start_ns = now,
        .last_ns = now,
        .hz = std.math.clamp(opts.hz, 1, 60),
        .pid = localsock.pid(),
        .token_hex = hex,
        .program = &.{},
        .token_path = &.{},
    };
    errdefer s.listener.?.close();
    s.program = try gpa.dupe(u8, opts.program);
    errdefer gpa.free(s.program);
    s.token_path = try gpa.dupe(u8, opts.token_path);
    errdefer gpa.free(s.token_path);
    if (opts.section) |name| s.section_name = try gpa.dupe(u8, name);
    errdefer gpa.free(s.section_name);
    {
        reg_lock.lock();
        defer reg_lock.unlock();
        s.addLocked(main);
        for (main.kids.items) |k| s.addLocked(k);
        running = s;
    }
    errdefer {
        reg_lock.lock();
        running = null;
        s.nodes.deinit(gpa);
        reg_lock.unlock();
    }
    hook.hooks.store(&table, .release);
    errdefer hook.hooks.store(null, .release);
    s.thread = try std.Thread.spawn(.{ .allocator = gpa, .stack_size = @import("sys.zig").small_stack }, Service.loop, .{s});
    return s;
}

/// Stops the service: no new node, each client ends, and the socket and
/// the token file go away.
pub fn stop(s: *Service) void {
    hook.hooks.store(null, .release);
    s.stopping.store(true, .release);
    if (s.listener) |*l| l.wake();
    if (s.thread) |t| t.join();
    for (&s.slots) |*slot| if (slot.thread) |t| t.join();
    {
        reg_lock.lock();
        defer reg_lock.unlock();
        running = null;
        s.nodes.deinit(s.gpa);
    }
    if (s.listener) |*l| l.close();
    if (s.token_path.len != 0) localsock.remove(s.token_path);
    s.gpa.free(s.program);
    s.gpa.free(s.token_path);
    s.gpa.free(s.section_name);
    s.gpa.destroy(s);
}

/// True for a name of a section: 1 to 16 of a-z, 0-9, and _, and no
/// field of the snapshot.
fn validSection(name: []const u8) bool {
    if (name.len == 0 or name.len > 16) return false;
    for (name) |c| switch (c) {
        'a'...'z', '0'...'9', '_' => {},
        else => return false,
    };
    for ([_][]const u8{ "protocol", "program", "pid", "t", "hz", "nodes" }) |f| if (std.mem.eql(u8, f, name)) return false;
    return true;
}

/// The error of a client. Unsafe: the folder of a default address, or the
/// socket or pipe, belongs to another user.
pub const ClientError = error{ NoService, BadToken, Protocol, Unsafe, OutOfMemory };

/// The longest reply line that a client reads. A longer reply, or bytes
/// with no end of line past it, is error.Protocol.
pub const max_reply = 4 << 20;

/// The folder to check for `addr` when it is the default address of a
/// process (`defaultAddress`): the folder of the socket on Linux and
/// macOS, and the folder of the token on Windows. Null for an address of
/// the person's choice.
fn defaultFolder(a: Allocator, addr: []const u8, env: *const fn ([]const u8) ?[]const u8) Allocator.Error!?[]const u8 {
    const win = builtin.os.tag == .windows;
    const base = if (win) std.fs.path.basenameWindows(addr) else std.fs.path.basenamePosix(addr);
    const head = if (win) "ztcl-observe-" else "observe-";
    const tail = if (win) "" else ".sock";
    if (!std.mem.startsWith(u8, base, head) or !std.mem.endsWith(u8, base, tail) or base.len <= head.len + tail.len) return null;
    const pid = std.fmt.parseInt(u32, base[head.len .. base.len - tail.len], 10) catch return null;
    if (!std.mem.eql(u8, try defaultAddress(a, pid, env), addr)) return null;
    if (win) return std.fs.path.dirnameWindows(try tokenPath(a, addr, env));
    return std.fs.path.dirnamePosix(addr);
}

/// Checks the folder of `addr` when it is a default address: a folder
/// of the user, as the service makes it, before a client reads the token
/// there.
pub fn checkAddress(a: Allocator, addr: []const u8, env: *const fn ([]const u8) ?[]const u8) ClientError!void {
    const dir = (try defaultFolder(a, addr, env)) orelse return;
    localsock.checkDir(dir) catch |e| return if (e == error.Unsafe) error.Unsafe else error.NoService;
}

/// Connects to the service at `addr`, sends the token of the file next
/// to it, and gives the line of one snapshot. The folder of a default
/// address and the user of the socket or pipe are checked before the
/// token goes out.
pub fn snapshotOf(a: Allocator, addr: []const u8, env: *const fn ([]const u8) ?[]const u8) ClientError![]u8 {
    try checkAddress(a, addr, env);
    var tbuf: [128]u8 = undefined;
    const token = localsock.readSecret(try tokenPath(a, addr, env), &tbuf) catch return error.NoService;
    var c = localsock.connect(addr) catch |e| return if (e == error.Unsafe) error.Unsafe else error.NoService;
    defer c.close();
    const first = std.fmt.allocPrint(a, "{{\"token\":\"{s}\"}}\n{{\"id\":1,\"op\":\"snapshot\"}}\n", .{std.mem.trim(u8, token, " \r\n")}) catch return error.OutOfMemory;
    localsock.writeAll(&c, first) catch return error.NoService;
    var buf: std.ArrayList(u8) = .empty;
    var lines: usize = 0;
    var start_at: usize = 0;
    while (true) {
        if (!c.wait(5000)) return error.Protocol;
        try buf.ensureUnusedCapacity(a, 16 << 10);
        const n = c.read(buf.unusedCapacitySlice()) catch return error.Protocol;
        if (n == 0) return if (lines == 0) error.BadToken else error.Protocol;
        buf.items.len += n;
        if (std.mem.indexOfScalarPos(u8, buf.items, start_at, '\n') == null and buf.items.len - start_at > max_reply) return error.Protocol;
        while (std.mem.indexOfScalarPos(u8, buf.items, start_at, '\n')) |end| {
            if (end - start_at > max_reply) return error.Protocol;
            const line = buf.items[start_at..end];
            start_at = end + 1;
            lines += 1;
            if (lines == 1) {
                if (!std.mem.startsWith(u8, line, "{\"hello\":")) return error.Protocol;
                continue;
            }
            return a.dupe(u8, line);
        }
    }
}
