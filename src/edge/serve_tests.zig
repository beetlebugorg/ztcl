//! The tests of the server (`serve.zig`, ztcl#1394) with a hostile
//! client: slow heads and bodies, pipelines, requests that smuggle a
//! second one, clients that do not read, and too many connections.
//! They use only the loopback address.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const serve = @import("serve.zig");
const handler = @import("handler.zig");
const interp = @import("../interp/interp.zig");
const aio = @import("../aio/aio.zig");
const sys = @import("../sys.zig");
const sock = @import("../sock.zig");
const thread = @import("../thread.zig");
const t = std.testing;

const script =
    \\proc handle {req} {
    \\    dict with req {}
    \\    switch $path {
    \\        /echo  { return [list body $body] }
    \\        /query { return [list body $query] }
    \\        /error { puts "before\x1b\[2J\u009b1mé"; error "secret of the server" }
    \\        /loop  { while 1 { catch { while 1 {} } } }
    \\        /sleep { after 300; return {body slept} }
    \\        /nap   { after 100000; return {body slept} }
    \\        /stuck { after 7; return {body slept} }
    \\        /gets  { lassign [chan pipe] r w; gets $r; return {body read} }
    \\        /puts  { lassign [chan pipe] r w; puts $w [string repeat x 1000000]; flush $w }
    \\        /left  { lassign [chan pipe] r w; fconfigure $w -buffersize 1000000; puts $w [string repeat x 900000]; return {body left} }
    \\        /big   { return [list body [string repeat x 8000000]] }
    \\        /state { incr ::n; return [list body $::n] }
    \\        /100   { return {status 100 body x} }
    \\        /split { return [list headers [list x "a\r\nSet-Cookie: b"] body x] }
    \\        /frame { return {headers {Content-Length 0} body x} }
    \\        /conn  { return {headers {Connection keep-alive} body x} }
    \\        /none  { return {status 204 body x} }
    \\    }
    \\    return {headers {content-type text/plain} body hi}
    \\}
;

/// A server in a thread of its own.
const Host = struct {
    s: *serve.Server,
    thread: std.Thread,
    result: anyerror!void = {},
    text: std.ArrayList(u8) = .empty,
    lock: thread.Lock = .{},
    over: bool = false,

    fn start(h: *Host, options: serve.Options) !void {
        h.* = .{ .s = undefined, .thread = undefined };
        var o = options;
        if (o.script.len == 0) o.script = script;
        o.listen.port = 0;
        o.log = .{ .ctx = h, .write = write };
        o.setup = .{ .f = setup };
        o.caps |= @backingInt(interp.Capability.event);
        var why: []const u8 = "";
        h.s = try .create(t.allocator, t.allocator, o, &why);
        h.thread = try .spawn(.{}, main, .{h});
    }
    fn main(h: *Host) void {
        h.result = h.s.run();
    }
    /// A second call does nothing, so a test that fails ends its server too. The threads of
    /// the server write into `text`, which is on the stack of the test.
    fn end(h: *Host) !void {
        if (h.over) return;
        h.over = true;
        h.s.stop();
        h.thread.join();
        h.s.destroy();
        h.text.deinit(t.allocator);
        try h.result;
    }
    /// The end after a failed check. A worker that never ends holds it up, so the line
    /// that failed comes first: else the log of a run that hangs has only the name of the test.
    fn failed(h: *Host, trace: ?*std.builtin.StackTrace) void {
        std.debug.print("a check failed, and the server ends now\n", .{});
        if (trace) |found| std.debug.dumpErrorReturnTrace(found);
        h.end() catch {};
    }
    fn setup(_: ?*anyopaque, w: *handler.Worker) anyerror!void {
        w.it.hosts.event = .{ .now = now, .sleep = sleep };
    }
    fn now(_: ?*anyopaque) i64 {
        return @intCast(aio.now() / 1000);
    }
    /// A host call that no cancel ends.
    fn sleep(_: ?*anyopaque, us: i64) void {
        // `after 7` is a native call that nothing ends for 2 s.
        aio.sys.sleepNs(if (us == 7000) 2000 * std.time.ns_per_ms else @intCast(us * 1000));
    }
    fn write(ctx: ?*anyopaque, text: []const u8) void {
        const h: *Host = @ptrCast(@alignCast(ctx.?));
        h.lock.lock();
        defer h.lock.unlock();
        h.text.appendSlice(t.allocator, text) catch {};
    }
    fn expectLog(h: *Host, want: []const u8, there: bool) !void {
        h.lock.lock();
        defer h.lock.unlock();
        if ((std.mem.indexOf(u8, h.text.items, want) != null) == there) return;
        std.debug.print("log:\n{s}\nwant ({}): {s}\n", .{ h.text.items, there, want });
        return error.TestUnexpectedResult;
    }
};

const Client = struct {
    fd: sys.Fd,
    in: std.ArrayList(u8) = .empty,

    fn open(h: *Host) !Client {
        const addr: sys.Addr = .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)), .port = h.s.port };
        return switch (sys.connectTo(addr, null, true)) {
            .fd => |fd| .{ .fd = fd },
            .err => error.Connect,
        };
    }
    fn close(c: *Client) void {
        sys.close(c.fd);
        c.in.deinit(t.allocator);
    }
    fn send(c: *Client, text: []const u8) !void {
        var rest = text;
        while (rest.len > 0) switch (sys.write(c.fd, rest)) {
            .n => |n| rest = rest[n..],
            else => return error.Closed,
        };
    }
    /// Reads more bytes. Gives false at the end of the stream.
    fn more(c: *Client, limit_ms: i32) !bool {
        var want = [_]sys.Want{.{ .fd = c.fd, .read = true }};
        sys.poll(t.allocator, &want, limit_ms);
        if (!want[0].can_read) return error.Timeout;
        var buf: [65536]u8 = undefined;
        switch (sys.read(c.fd, &buf)) {
            .n => |n| {
                try c.in.appendSlice(t.allocator, buf[0..n]);
                return n > 0;
            },
            else => return false,
        }
    }
    /// Checks the status and the body of the next response.
    fn expect(c: *Client, status: []const u8, body: []const u8) !void {
        while (std.mem.indexOf(u8, c.in.items, "\r\n\r\n") == null) if (!try c.more(5000)) return error.Closed;
        const head = std.mem.indexOf(u8, c.in.items, "\r\n\r\n").? + 4;
        errdefer std.debug.print("response: {s}\n", .{c.in.items[0..@min(c.in.items.len, 400)]});
        try t.expectEqualStrings(status, c.in.items["HTTP/1.1 ".len..][0..3]);
        while (c.in.items.len < head + body.len) if (!try c.more(5000)) return error.Closed;
        try t.expectEqualStrings(body, c.in.items[head..][0..body.len]);
        const rest = c.in.items.len - head - body.len;
        @memmove(c.in.items[0..rest], c.in.items[head + body.len ..]);
        c.in.items.len = rest;
    }
    /// Checks that the server closes, with no byte more.
    fn expectEnd(c: *Client, limit_ms: i32) !void {
        while (try c.more(limit_ms)) {}
        try t.expectEqualStrings("", c.in.items);
    }
    fn get(c: *Client, path: []const u8) !void {
        var buf: [256]u8 = undefined;
        try c.send(try std.fmt.bufPrint(&buf, "GET {s} HTTP/1.1\r\nHost: x\r\n\r\n", .{path}));
    }
};

fn since(start: u64) u64 {
    return (aio.now() - start) / std.time.ns_per_ms;
}

const ok = "GET /hi HTTP/1.1\r\nHost: x\r\n\r\n";

test "serve: requests on one connection, and the log" {
    if (comptime !serve.supported) return error.SkipZigTest;
    for ([_]aio.Backend{ .auto, if (builtin.os.tag == .linux) .epoll else .auto }) |backend| {
        var h: Host = undefined;
        try h.start(.{ .script = "", .backend = backend, .max_requests = 8 });
        errdefer h.failed(@errorReturnTrace());
        {
            var c = try Client.open(&h);
            defer c.close();
            try c.get("/hi?name=secret");
            try c.expect("200", "hi");
            try c.get("/query?a=1&b=x+y");
            try c.expect("200", "a 1 b {x y}");
            // Each request has a new interpreter.
            for (0..2) |_| {
                try c.get("/state");
                try c.expect("200", "1");
            }
            // One byte in each packet.
            for ("POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2;x=y\r\nde\r\n0\r\n\r\n") |b| try c.send(&.{b});
            try c.expect("200", "abcde");
            // A HEAD and a 204 have no body, and the next response follows.
            try c.send("HEAD /hi HTTP/1.1\r\nHost: x\r\n\r\n");
            try c.expect("200", "");
            try c.get("/none");
            try c.expect("204", "");
            // The last request of the connection.
            try c.get("/hi");
            try c.expect("200", "hi");
            try c.expectEnd(3000);
            // HTTP/1.0 and `Connection: close` close too.
            for ([_][]const u8{ "GET / HTTP/1.0\r\n\r\n", "GET / HTTP/1.1\r\nHost: x\r\nConnection: x, Close\r\n\r\n" }) |q| {
                var d = try Client.open(&h);
                defer d.close();
                try d.send(q);
                try d.expect("200", "hi");
                try d.expectEnd(3000);
            }
            try h.expectLog("Z\t127.0.0.1\tGET\t/hi\t200\t", true);
            try h.expectLog("\tok\n", true);
            // The query can have a secret, so the log has only the path.
            try h.expectLog("secret", false);
        }
        try h.end();
    }
}

test "serve: a failure gives 500 with no details" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .limits = .{ .compute = 100_000 } });
    errdefer h.failed(@errorReturnTrace());
    {
        var c = try Client.open(&h);
        defer c.close();
        // The connection and the worker go on after each failure.
        for ([_][]const u8{ "/error", "/loop", "/100", "/split", "/frame", "/conn" }) |p| {
            try c.get(p);
            try c.expect("500", "internal error");
            try c.get("/state");
            try c.expect("200", "1");
        }
        try h.expectLog("\tscript_error\n  | before\\x1b[2J\\x9b1mé\n  ! script_error: secret of the server\n", true);
        try h.expectLog("GET\t/loop\t500\t100000\t", true);
        try h.expectLog("\tcompute\n", true);
        try h.expectLog("GET\t/split\t500", true);
    }
    try h.end();
}

test "serve: a pipeline runs in order" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .workers = 4, .header_ms = 1000 });
    errdefer h.failed(@errorReturnTrace());
    {
        var c = try Client.open(&h);
        defer c.close();
        // The last request comes in two parts.
        try c.send("GET /sleep HTTP/1.1\r\nHost: x\r\n\r\nPOST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc" ++ ok ++ "GET /state HT");
        try c.expect("200", "slept");
        try c.expect("200", "abc");
        try c.expect("200", "hi");
        try c.send("TP/1.1\r\nHost: x\r\n\r\n");
        try c.expect("200", "1");
        // The body of a request is no request.
        try c.send("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 30\r\n\r\n" ++ ok);
        try c.send("x");
        try c.expect("200", ok ++ "x");
    }
    try h.end();
}

test "serve: a refused request closes, and nothing after it runs" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .limits = .{ .body = 100 }, .linger_ms = 200 });
    errdefer h.failed(@errorReturnTrace());
    const evil = "GET /evil HTTP/1.1\r\nHost: x\r\n\r\n";
    const cases = [_][3][]const u8{
        .{ "400", "bad_request", "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n" },
        .{ "400", "bad_request", "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nContent-Length: 5\r\n\r\n" },
        .{ "400", "bad_request", "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: xchunked\r\n\r\n" },
        .{ "400", "bad_request", "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n1\r\nabc\r\n0\r\n\r\n" },
        .{ "400", "bad_request", "GET /\r\n\r\n" },
        .{ "413", "too_large", "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 101\r\n\r\n" },
        .{ "413", "too_large", "POST /echo HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 101\r\n\r\n" },
        .{ "505", "version", "GET / HTTP/2.0\r\nHost: x\r\n\r\n" },
    };
    for (cases) |k| {
        var c = try Client.open(&h);
        defer c.close();
        // A good request first, so the bad one is on a kept connection.
        try c.send(ok);
        try c.expect("200", "hi");
        try c.send(k[2]);
        c.send(evil) catch {};
        try c.expect(k[0], k[1]);
        try c.expectEnd(3000);
    }
    try h.expectLog("/evil", false);
    try h.expectLog("\t-\t-\t413\t0\t0\t0.000\ttoo_large\n", true);
    try h.end();
}

test "serve: 100 Continue goes out one time" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "" });
    errdefer h.failed(@errorReturnTrace());
    {
        var c = try Client.open(&h);
        defer c.close();
        const head = "POST /echo HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n";
        // Two requests: each one gets its own.
        for (0..2) |_| {
            try c.send(head);
            try c.expect("100", "");
            for ("hello") |b| {
                try c.send(&.{b});
                aio.sys.sleepNs(10 * std.time.ns_per_ms);
            }
            try c.expect("200", "hello");
        }
        // The body came with the head, so the client does not wait.
        try c.send(head ++ "hello");
        try c.expect("200", "hello");
    }
    try h.end();
}

test "serve: each phase of a slow client has a time limit" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .idle_ms = 200, .header_ms = 300, .body_ms = 400, .write_ms = 300, .linger_ms = 100 });
    errdefer h.failed(@errorReturnTrace());
    // A byte each 20 ms does not extend the limit.
    const slow = [_]struct { []const u8, []const u8, u64 }{
        .{ "GET / HTTP/1.1\r\nHost: x\r\nX: ", "a", 300 },
        .{ "POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\n", "b", 400 },
        .{ "POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n", "1\r\nb\r\n", 400 },
    };
    for (slow) |k| {
        var c = try Client.open(&h);
        defer c.close();
        const start = aio.now();
        try c.send(k[0]);
        for (0..400) |i| {
            c.send(&.{k[1][i % k[1].len]}) catch break;
            if (since(start) > 3000) break;
            aio.sys.sleepNs(20 * std.time.ns_per_ms);
        }
        try t.expect(since(start) >= k[2] - 10 and since(start) < 2500);
        try c.expectEnd(100);
    }
    // A client that sends nothing, before and after a request.
    for ([_]bool{ false, true }) |used| {
        var c = try Client.open(&h);
        defer c.close();
        if (used) {
            try c.get("/");
            try c.expect("200", "hi");
        }
        const start = aio.now();
        try c.expectEnd(2500);
        try t.expect(since(start) >= 190);
    }
    try h.expectLog("/echo", false);
    try h.end();
}

test "serve: a client that never reads holds no worker" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .write_ms = 300, .write_rate = 16_000, .buffers = 20 << 20 });
    errdefer h.failed(@errorReturnTrace());
    {
        var dead: [2]Client = undefined;
        for (&dead) |*c| {
            c.* = try Client.open(&h);
            try c.get("/big");
        }
        defer for (&dead) |*c| c.close();
        // One worker serves the other clients at the same time.
        var c = try Client.open(&h);
        defer c.close();
        try c.get("/hi");
        try c.expect("200", "hi");
        // Two responses of 8 MB wait, so a third one is above the cap.
        try c.get("/big");
        try c.expect("503", "busy");
        // The limit of 8 MB is 300 ms and 500 ms more.
        aio.sys.sleepNs(2000 * std.time.ns_per_ms);
        for (&dead) |*d| {
            // The bytes in the socket buffers come, then the end.
            while (d.more(1000) catch return error.StillOpen) {}
            try t.expect(d.in.items.len < 8_000_000);
        }
        // The memory is free again.
        var e = try Client.open(&h);
        defer e.close();
        try e.get("/big");
        while (e.in.items.len < 8_000_000) if (!try e.more(5000)) return error.Closed;
    }
    try h.end();
}

test "serve: a time limit of 0 also ends a wait" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .handler_ms = 0, .grace_ms = 1000, .queue_ms = 100, .caps = @backingInt(interp.Capability.channels) });
    errdefer h.failed(@errorReturnTrace());
    {
        var c = try Client.open(&h);
        defer c.close();
        const from = aio.now();
        try c.get("/gets");
        try c.expect("500", "internal error");
        try t.expect(since(from) < 1000);
    }
    // The end joins the worker, so a worker that waits for ever stops here.
    try h.end();
}

test "serve: the time limit of a handler" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    // /state, /left and /hi have to end before this limit, also on a slow computer.
    try h.start(.{ .script = "", .handler_ms = 400, .grace_ms = 1000, .queue_ms = 100, .caps = @backingInt(interp.Capability.channels), .limits = .{ .compute = std.math.maxInt(u64) } });
    errdefer h.failed(@errorReturnTrace());
    {
        var c = try Client.open(&h);
        defer c.close();
        // A catch does not stop the cancel, and the next request runs.
        try c.get("/loop");
        try c.expect("500", "internal error");
        try c.get("/state");
        try c.expect("200", "1");
        try h.expectLog("\ttime\n  ! time: the request took too much time", true);
        // A sleep, a read, and a write that wait end with the request.
        for ([_][]const u8{ "/nap", "/gets", "/puts" }) |path| {
            const from = aio.now();
            try c.get(path);
            try c.expect("500", "internal error");
            // Before the grace is over, which closes the connection.
            try t.expect(since(from) < 1000);
        }
        // The bytes that a pipe did not take hold up no later request.
        try c.get("/left");
        try c.expect("200", "left");
        try c.get("/hi");
        try c.expect("200", "hi");
        // A native call of 2 s (`sleep`) does not see the cancel: the
        // connection closes first, and a request behind it gets 503.
        const start = aio.now();
        try c.get("/stuck");
        aio.sys.sleepNs(20 * std.time.ns_per_ms);
        var d = try Client.open(&h);
        defer d.close();
        try d.get("/hi");
        try c.expectEnd(5000);
        try t.expect(since(start) < 1900);
        try d.expect("503", "busy");
        aio.sys.sleepNs((2500 -| since(start)) * std.time.ns_per_ms);
        var e = try Client.open(&h);
        defer e.close();
        try e.get("/state");
        try e.expect("200", "1");
    }
    try h.end();
}

test "serve: a new client takes the place of an idle or a slow one" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var h: Host = undefined;
    try h.start(.{ .script = "", .max_conns = 4, .evict_ms = 100 });
    errdefer h.failed(@errorReturnTrace());
    {
        var held: [4]Client = undefined;
        for (&held, 0..) |*c, i| {
            c.* = try Client.open(&h);
            if (i % 2 == 0) {
                try c.get("/");
                try c.expect("200", "hi");
            } else try c.send("GET / HTTP/1.1\r\nHost: ");
        }
        defer for (&held) |*c| c.close();
        // More clients than places: each one gets its answer.
        for (0..12) |_| {
            var c = try Client.open(&h);
            defer c.close();
            try c.get("/");
            try c.expect("200", "hi");
        }
        try held[0].expectEnd(1000);
    }
    try h.end();
}

test "serve: a stop lets the running request end" {
    if (comptime !serve.supported) return error.SkipZigTest;
    for ([_]aio.Backend{ .auto, if (builtin.os.tag == .linux) .epoll else .auto }) |backend| {
        var h: Host = undefined;
        try h.start(.{ .script = "", .linger_ms = 100, .backend = backend });
        errdefer h.failed(@errorReturnTrace());
        const port = h.s.port;
        {
            var idle = try Client.open(&h);
            defer idle.close();
            var part = try Client.open(&h);
            defer part.close();
            try part.send("GET / HT");
            // One request runs, and one waits for the worker.
            var c: [2]Client = undefined;
            for (&c) |*x| {
                x.* = try Client.open(&h);
                // The second request of the pipeline does not run.
                try x.send("GET /sleep HTTP/1.1\r\nHost: x\r\n\r\nGET /late HTTP/1.1\r\nHost: x\r\n\r\n");
            }
            defer for (&c) |*x| x.close();
            aio.sys.sleepNs(100 * std.time.ns_per_ms);
            h.s.stop();
            try idle.expectEnd(1000);
            try part.expectEnd(1000);
            for (&c) |*x| {
                try x.expect("200", "slept");
                try x.expectEnd(1000);
            }
            h.thread.join();
            try h.result;
            try h.expectLog("/late", false);
            const addr: sys.Addr = .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)), .port = port };
            try t.expect(sys.connectTo(addr, null, true) == .err);
        }
        h.s.destroy();
        h.text.deinit(t.allocator);
    }
}

test "serve: the policy, and a script that does not load" {
    if (comptime !serve.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var why: []const u8 = "";
    var o: serve.Options = .{ .script = "proc handle {r} {}", .listen = .{ .port = 0 } };
    try t.expectError(error.Denied, serve.Server.create(t.allocator, arena.allocator(), o, &why));
    o.net = .{ .allow = &.{.{ .net = .{ .bytes = .{ 10, 0, 0, 0 } ++ @as([12]u8, @splat(0)) }, .bits = 8 }} };
    try t.expectError(error.Denied, serve.Server.create(t.allocator, arena.allocator(), o, &why));
    o.net = .any;
    o.script = "error boom";
    try t.expectError(error.Script, serve.Server.create(t.allocator, arena.allocator(), o, &why));
    try t.expect(std.mem.startsWith(u8, why, "boom"));

    // macOS has only 127.0.0.1 on its loopback device.
    if (builtin.os.tag != .linux) return;
    // The policy holds for each peer too: the address of the listener is
    // in the rules, and the address of the client is not.
    var h: Host = undefined;
    try h.start(.{ .script = "", .net = .{ .allow = &.{.{ .net = .{ .bytes = .{ 127, 0, 0, 2 } ++ @as([12]u8, @splat(0)) }, .bits = 32 }} }, .listen = .{ .bytes = .{ 127, 0, 0, 2 } ++ @as([12]u8, @splat(0)) } });
    errdefer h.failed(@errorReturnTrace());
    const from: sys.Addr = .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) };
    const to: sys.Addr = .{ .bytes = .{ 127, 0, 0, 2 } ++ @as([12]u8, @splat(0)), .port = h.s.port };
    var c: Client = .{ .fd = sys.connectTo(to, from, true).fd };
    try c.expectEnd(2000);
    c.close();
    try h.end();
}
