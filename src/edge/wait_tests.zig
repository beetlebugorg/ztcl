//! The tests of the waits of a handler for a peer (ztcl#2673): each one
//! ends at `Interp.wait_limit` or at a cancel, and the worker then runs
//! the next request. The peers are on loopback, and say nothing.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const edge = @import("handler.zig");
const serve = @import("serve.zig");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const sys = @import("../sys.zig");
const pem = @import("../tls/pem.zig");
const record = @import("../tls/record.zig");
const client = @import("../tls/client.zig");
const server = @import("../tls/server.zig");
const t = std.testing;

const loopback: sys.Addr = .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) };

fn fdOf(r: sys.SockResult) !sys.Fd {
    return switch (r) {
        .fd => |fd| fd,
        .err => error.SkipZigTest,
    };
}

/// A port whose queue of connections is full, so a connect gets no answer.
const Full = struct {
    fds: [64]sys.Fd = undefined,
    n: usize = 0,
    port: u16 = 0,

    fn open(f: *Full) !void {
        const backlog = sys.listen_backlog;
        sys.listen_backlog = 0;
        defer sys.listen_backlog = backlog;
        f.fds[0] = try fdOf(sys.listenAt(loopback, false));
        f.n = 1;
        errdefer f.close();
        f.port = sys.sockName(f.fds[0]).?.port;
        var to = loopback;
        to.port = f.port;
        while (f.n < f.fds.len) {
            f.fds[f.n] = try fdOf(sys.connectTo(to, null, false));
            f.n += 1;
            var w = [_]sys.Want{.{ .fd = f.fds[f.n - 1], .write = true }};
            sys.poll(t.allocator, &w, 100);
            if (!w[0].can_write) return;
        }
        return error.SkipZigTest;
    }

    fn close(f: *Full) void {
        for (f.fds[0..f.n]) |fd| sys.close(fd);
    }
};

/// A TLS server that ends the handshake of each connection, and then
/// neither reads nor writes. It keeps the connections until `stop`.
const Stuck = struct {
    listener: std.Io.net.Server,
    stop: std.atomic.Value(bool) = .init(false),

    fn run(e: *Stuck) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        var open: std.ArrayList(std.Io.net.Stream) = .empty;
        defer for (open.items) |s| s.close(t.io);
        while (true) {
            const s = e.listener.accept(t.io) catch return;
            open.append(arena.allocator(), s) catch return;
            if (e.stop.load(.acquire)) return;
            greet(arena.allocator(), s) catch {};
        }
    }

    fn greet(a: std.mem.Allocator, stream: std.Io.net.Stream) !void {
        var blocks = pem.Iterator.init(@embedFile("../tls/testdata/server/p256.pem"));
        const cert = (try blocks.next(a)).?;
        const key = try pem.privateKey((try blocks.next(a)).?);
        var sr = stream.reader(t.io, try a.alloc(u8, record.max_record));
        var sw = stream.writer(t.io, try a.alloc(u8, record.max_record));
        const s = try a.create(server.Server);
        var ent: server.Entropy = undefined;
        t.io.random(std.mem.asBytes(&ent));
        s.init(.{ .chain = &.{cert.der}, .key = key }, ent);
        while (true) {
            const ev = try s.handleRecord(&sw.interface, try client.readRecord(&sr.interface));
            try sw.interface.flush();
            if (ev == .handshake_done) return;
        }
    }

    fn end(e: *Stuck, th: std.Thread) void {
        e.stop.store(true, .release);
        if (e.listener.socket.address.connect(t.io, .{ .mode = .stream })) |s| s.close(t.io) else |_| {}
        th.join();
        e.listener.deinit(t.io);
    }
};

/// Each path of the handler is one wait. `$mute` is a port that takes
/// connections and says nothing, and `$full` one that does not answer.
const script =
    \\package require ztcl::tls
    \\package require udp
    \\package require ztcl::dns
    \\proc tls {port} { ztcl::tls socket -verify 0 127.0.0.1 $port }
    \\proc fill {s} { while 1 { puts -nonewline $s [string repeat x 100000]; flush $s } }
    \\proc handle {req} {
    \\    lassign [dict get $req body] full mute stuck
    \\    switch [dict get $req path] {
    \\        /ok { return {body ok} }
    \\        /dns { socket silent.test 80 }
    \\        /resolve { ztcl::dns resolve silent.test }
    \\        /connect { socket 127.0.0.1 $full }
    \\        /async-puts { set s [socket -async 127.0.0.1 $full]; puts $s x; flush $s }
    \\        /async-gets { set s [socket -async 127.0.0.1 $full]; gets $s }
    \\        /async-dns { set s [socket -async silent.test 80]; gets $s }
    \\        /gets { gets [socket 127.0.0.1 $mute] }
    \\        /puts { fill [socket 127.0.0.1 $mute] }
    \\        /tls-connect { tls $full }
    \\        /tls-dns { ztcl::tls socket silent.test 443 }
    \\        /handshake { tls $mute }
    \\        /import { ztcl::tls import [socket 127.0.0.1 $mute] -verify 0 }
    \\        /tls-gets { gets [tls $stuck] }
    \\        /tls-puts { fill [tls $stuck] }
    \\        /udp { gets [ztcl::socket udp -myaddr 127.0.0.1] }
    \\        /child-after { child {after 100000} }
    \\        /child-vwait { child {vwait forever} }
    \\        /left-open {
    \\            # The text stays in the buffers, for the end of the request.
    \\            foreach s [list [socket 127.0.0.1 $mute] [tls $stuck]] {
    \\                fconfigure $s -blocking 0 -buffersize 1000000
    \\                fill2 $s
    \\                fconfigure $s -blocking 1
    \\            }
    \\            return {body left}
    \\        }
    \\    }
    \\}
    \\proc fill2 {s} { for {set i 0} {$i < 80} {incr i} { puts -nonewline $s [string repeat x 100000] } }
    \\proc child {body} {
    \\    interp create c
    \\    c eval $body
    \\}
;

/// The waits that end with the error of the limit.
const waits = [_][]const u8{
    "/dns",  "/resolve",     "/connect",     "/async-puts",  "/async-gets", "/async-dns", "/gets",
    "/puts", "/tls-dns",     "/handshake",   "/tls-connect", "/import",     "/tls-gets",  "/tls-puts",
    "/udp",  "/child-after", "/child-vwait",
};

fn now(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(t.io).toNanoseconds(), 1000));
}

fn sleep(_: ?*anyopaque, us: i64) void {
    @import("../proc.zig").sleepMs(@intCast(@max(1, @divFloor(us, 1000))));
}

const Rig = struct {
    w: edge.Worker,
    arena: std.heap.ArenaAllocator,
    log: std.ArrayList(u8) = .empty,
    full: Full = .{},
    mute: sys.Fd,
    dns: sys.Fd,
    servers: [1]sys.Addr,
    stuck: Stuck,
    th: std.Thread,
    body: []const u8,

    fn init(h: *Rig, text: []const u8) !void {
        if (comptime !serve.supported) return error.SkipZigTest;
        for ([_][]const u8{ "ztcl::tls", "udp", "ztcl::dns" }) |m| if (mods.find(m) == null) return error.SkipZigTest;
        h.* = .{ .w = undefined, .arena = .init(t.allocator), .mute = undefined, .dns = undefined, .servers = undefined, .stuck = undefined, .th = undefined, .body = undefined };
        errdefer h.arena.deinit();
        try h.full.open();
        errdefer h.full.close();
        h.mute = try fdOf(sys.listenAt(loopback, false));
        errdefer sys.close(h.mute);
        // A name server that takes each query and gives no answer.
        h.dns = try fdOf(sys.udpBind(loopback));
        errdefer sys.close(h.dns);
        h.servers = .{sys.sockName(h.dns).?};
        h.stuck = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(t.io, .{}) };
        h.th = try std.Thread.spawn(.{}, Stuck.run, .{&h.stuck});
        errdefer h.stuck.end(h.th);
        h.body = try std.fmt.allocPrint(h.arena.allocator(), "{d} {d} {d}", .{ h.full.port, sys.sockName(h.mute).?.port, h.stuck.listener.socket.address.getPort() });
        try h.w.init(t.allocator, text, interp.Capability.parse("socket,channels,package,event,clock,interp").?, .{ .compute = 1 << 40 });
        h.w.log = .{ .ctx = h, .write = write };
        h.w.it.hosts.net = .any;
        h.w.it.hosts.dns_servers = &h.servers;
        h.w.it.hosts.event = .{ .now = now, .sleep = sleep };
    }

    fn deinit(h: *Rig) void {
        h.w.deinit();
        h.stuck.end(h.th);
        sys.close(h.dns);
        sys.close(h.mute);
        h.full.close();
        h.log.deinit(t.allocator);
        h.arena.deinit();
    }

    fn write(ctx: ?*anyopaque, _: edge.Log.Kind, text: []const u8) void {
        const h: *Rig = @ptrCast(@alignCast(ctx.?));
        h.log.print(t.allocator, "{s}\n", .{text}) catch @panic("OOM");
    }

    fn get(h: *Rig, path: []const u8) !edge.Response {
        return h.w.run(.{ .method = "GET", .path = path, .body = h.body }, h.arena.allocator());
    }

    /// The request `path` ends with `reason` in time, and the next one runs.
    fn ends(h: *Rig, path: []const u8, reason: edge.Reason, log: []const u8) !void {
        errdefer std.debug.print("{s}: {s}\n", .{ path, h.log.items });
        h.log.clearRetainingCapacity();
        const start = now(null);
        const r = try h.get(path);
        try t.expectEqual(reason, r.reason);
        try t.expect(std.mem.indexOf(u8, h.log.items, log) != null);
        try t.expectEqualStrings("ok", (try h.get("/ok")).body);
        // The limit is 150 ms. The rest is for a slow machine.
        try t.expect(now(null) - start < 5_000_000);
    }
};

test "edge: each wait for a peer that says nothing ends at the limit (#2673)" {
    var h: Rig = undefined;
    try h.init(script);
    defer h.deinit();
    h.w.it.wait_limit = 150_000;
    for (waits) |path| try h.ends(path, .script_error, "the wait ran past the wall time limit");
    // /left-open ends well after a TLS handshake with the peer of this test.
    // In a Debug build on a busy machine the handshake alone can last more
    // than 150 ms, so this request has a limit of its own.
    h.w.it.wait_limit = 2_000_000;
    try h.ends("/left-open", .ok, "");
}

test "edge: a cancel ends each wait, also in a catch and in a child (#2673)" {
    var h: Rig = undefined;
    // The handler tries its wait again and again.
    const again = script ++
        \\
        \\rename handle once
        \\proc handle {req} {
        \\    if {[dict get $req path] eq "/ok"} { return {body ok} }
        \\    while 1 { catch { once $req }; catch { interp delete c } }
        \\}
        \\rename child child1
        \\proc child {body} { child1 "while 1 { catch { $body } }" }
    ;
    try h.init(again);
    defer h.deinit();
    h.w.it.wait_limit = 60_000;
    const Stop = struct {
        fn run(w: *edge.Worker) void {
            sleep(null, 200_000);
            w.cancel();
        }
    };
    for (waits) |path| {
        const th = try std.Thread.spawn(.{}, Stop.run, .{&h.w});
        defer th.join();
        try h.ends(path, .time, "the request took too much time");
    }
}
