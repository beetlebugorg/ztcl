//! Tests of the package `tls` (`lib/tls.tcl`, ztcl#1491) and of
//! `ztcl::tls import` and `status`, against the TLS 1.3 server of
//! `tls/server.zig` on loopback. The server has the self-signed P-256
//! certificate of `tls/testdata/server/`, which is no CA, so the
//! client turns the chain check off with `-require 0`. It still checks
//! the signature of the handshake.
//!
//! The server echoes each record of data with "echo:" before it. With
//! `starttls`, it first reads the line "STARTTLS" in plain text and
//! answers "OK", as an XMPP or SMTP server does.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const modules = @import("modules.zig");
const server = @import("tls/server.zig");
const client = @import("tls/client.zig");
const pem = @import("tls/pem.zig");
const record = @import("tls/record.zig");
const Cap = tcl.interp.Capability;

const Echo = struct {
    listener: std.Io.net.Server,
    starttls: bool = false,

    fn run(e: *Echo) void {
        e.serve() catch {};
    }

    fn serve(e: *Echo) !void {
        const io = std.testing.io;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var blocks = pem.Iterator.init(@embedFile("tls/testdata/server/p256.pem"));
        const cert = (try blocks.next(a)).?;
        const key = try pem.privateKey((try blocks.next(a)).?);
        const chain = [_][]const u8{cert.der};
        const stream = try e.listener.accept(io);
        defer stream.close(io);
        const rbuf = try a.alloc(u8, record.max_record);
        const wbuf = try a.alloc(u8, record.max_record);
        var sr = stream.reader(io, rbuf);
        var sw = stream.writer(io, wbuf);
        const r = &sr.interface;
        const w = &sw.interface;
        if (e.starttls) {
            const line = try r.takeDelimiterInclusive('\n');
            if (!std.mem.eql(u8, line, "STARTTLS\n")) return error.BadLine;
            try w.writeAll("OK\n");
            try w.flush();
        }
        const s = try a.create(server.Server);
        var ent: server.Entropy = undefined;
        io.random(std.mem.asBytes(&ent));
        const alpn = [_][]const u8{"xmpp-client"};
        s.init(.{ .chain = &chain, .key = key, .alpn = &alpn }, ent);
        while (true) {
            const rec = try client.readRecord(r);
            switch (try s.handleRecord(w, rec)) {
                .data => |d| {
                    const reply = try std.mem.concat(a, u8, &.{ "echo:", d });
                    try s.write(w, reply);
                },
                .closed => {
                    try w.flush();
                    return;
                },
                else => {},
            }
            try w.flush();
        }
    }
};

fn setup(it: *tcl.Interp) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(Cap.package) | @backingInt(Cap.socket) | @backingInt(Cap.channels));
}

fn eval(it: *tcl.Interp, s: []const u8) ![]const u8 {
    const v = it.eval(s) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    return it.str(v);
}

test "package tls: tls::socket and tls::status against a loopback server" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    var e: Echo = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}) };
    defer e.listener.deinit(io);
    const th = try std.Thread.spawn(.{}, Echo.run, .{&e});
    defer th.join();
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    var buf: [1024]u8 = undefined;
    const script = try std.fmt.bufPrint(&buf,
        \\package require tls
        \\set s [tls::socket -require 0 -servername localhost.test -alpn xmpp-client 127.0.0.1 {d}]
        \\puts -nonewline $s hello; flush $s
        \\set got [read $s 10]
        \\set st [tls::status $s]
        \\set out [list $got [dict get $st version] [dict get $st alpn] [dict get $st subject] [dict get $st issuer] \
        \\    [dict get $st notBefore] [string length [dict get $st sha256_hash]] [tls::handshake $s] \
        \\    [dict keys [tls::status -local $s]] [string match "-----BEGIN CERTIFICATE-----*" [dict get $st certificate]]]
        \\close $s
        \\set out
    , .{e.listener.socket.address.getPort()});
    try std.testing.expectEqualStrings(
        "echo:hello TLSv1.3 xmpp-client CN=localhost.test CN=localhost.test {Nov 27 07:24:16 2026 GMT} 64 1 {version cipher sbits alpn} 1",
        try eval(&it, script),
    );
}

test "a TLS channel goes to another heap, and lives past the interp that opened it (#2569)" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    for ([_][]const u8{ "share", "transfer" }) |op| {
        var e: Echo = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}) };
        defer e.listener.deinit(io);
        const th = try std.Thread.spawn(.{}, Echo.run, .{&e});
        defer th.join();
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var path: [256]u8 = undefined;
        try tcl.fsroot.setRoot(&it, try std.fmt.bufPrint(&path, ".zig-cache/tmp/{s}", .{tmp.sub_path}));
        try it.allow(@backingInt(Cap.package) | @backingInt(Cap.socket) | @backingInt(Cap.channels) | @backingInt(Cap.interp));
        it.child_own_heap = true;
        var buf: [1024]u8 = undefined;
        const script = try std.fmt.bufPrint(&buf,
            \\interp create c; interp create d
            \\set s [c eval {{package require ztcl::tls; ztcl::tls socket -verify 0 -servername localhost.test 127.0.0.1 {d}}}]
            \\c eval "puts -nonewline $s hello; flush $s"; set out [c eval "read $s 6"]
            \\interp {s} c $s {{}}; lappend out [read $s 4]; interp delete c
            \\puts -nonewline $s two; flush $s; lappend out [read $s 6]
            \\interp transfer {{}} $s d; lappend out [d eval "read $s 2"]
            \\d eval "puts -nonewline $s three; flush $s"; lappend out [d eval "read $s 10"]
            \\interp delete d; set out
        , .{ e.listener.socket.address.getPort(), op });
        try std.testing.expectEqualStrings("echo:h ello echo:t wo echo:three", try eval(&it, script));
    }
}

test "package tls: tls::import starts TLS on an open socket" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    var e: Echo = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .starttls = true };
    defer e.listener.deinit(io);
    const th = try std.Thread.spawn(.{}, Echo.run, .{&e});
    defer th.join();
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    var buf: [1024]u8 = undefined;
    const script = try std.fmt.bufPrint(&buf,
        \\package require tls
        \\set s [socket 127.0.0.1 {d}]
        \\fconfigure $s -translation binary
        \\puts $s STARTTLS; flush $s
        \\set ok [gets $s]
        \\set plain [list [catch {{ztcl::tls status $s}} m] [string match {{*is not a TLS channel}} $m]]
        \\tls::import $s -require 0
        \\puts -nonewline $s secret; flush $s
        \\set got [read $s 11]
        \\set v [dict get [tls::status $s] version]
        \\close $s
        \\list $ok $got $v $plain
    , .{e.listener.socket.address.getPort()});
    try std.testing.expectEqualStrings("OK echo:secret TLSv1.3 {1 1}", try eval(&it, script));
}

test "ztcl::tls: -timeout ends the handshake with a peer that does not answer (#2458)" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    // No event loop runs, so the connection waits in the listen queue
    // of the server, and no byte comes back.
    try std.testing.expectEqualStrings("1 {ZTCL TLS TIMEOUT} {TLS handshake timed out after 150 ms} 1 1 {ZTCL TLS TIMEOUT}", try eval(&it,
        \\package require ztcl::tls
        \\set srv [socket -server {apply {{c a p} {}}} -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set s [socket 127.0.0.1 $port]
        \\set r [catch {ztcl::tls import $s -verify 0 -timeout 150} m o]
        \\set import [list $r [dict get $o -errorcode] $m]
        \\# The channel stays open after the timeout, and the caller closes it.
        \\set open [expr {$s in [chan names]}]
        \\close $s
        \\set r [catch {ztcl::tls socket -verify 0 -timeout 50 127.0.0.1 $port} m o]
        \\close $srv
        \\concat $import $open [list $r [dict get $o -errorcode]]
    ));
}

test "package tls: ztcl::tls socket as the https command of http, with -timeout" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const modes = [_]Https.Mode{.answer};
    var h: Https = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .modes = &modes };
    defer h.listener.deinit(io);
    const th = try std.Thread.spawn(.{}, Https.run, .{&h});
    defer th.join();
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    try it.allow(@backingInt(Cap.event));
    it.hosts.event = .{ .now = realNow, .sleep = realSleep };
    var port_buf: [8]u8 = undefined;
    try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{h.listener.socket.address.getPort()}) });
    const script =
        \\package require http
        \\package require ztcl::tls
        \\http::register https 443 {ztcl::tls socket -verify 0}
        \\set t [http::geturl https://127.0.0.1:$port/ -timeout 20000]
        \\list [http::status $t] [http::ncode $t]
    ;
    try std.testing.expectEqualStrings("ok 200", try eval(&it, script));
    // A value stays a value.
    try std.testing.expectEqualStrings("bad option \"-x\": must be -alpn, -cadata, -servername, -timeout, or -verify", try eval(&it, "catch {ztcl::tls socket -servername -async -x 1 127.0.0.1 1} m; set m"));
}

test "package tls: the options that ztcl::tls cannot keep" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    _ = try eval(&it, "package require tls");
    const cases = [_][2][]const u8{
        .{ "tls::socket -tls1 1 127.0.0.1 1", "{TLS UNSUPPORTED} {tls::socket: -tls1 is not supported: ztcl::tls has TLS 1.3 only}" },
        .{ "tls::socket -tls1.3 0 127.0.0.1 1", "{TLS UNSUPPORTED} {tls::socket: -tls1.3 0 is not supported: ztcl::tls has TLS 1.3 only}" },
        .{ "tls::socket -cipher AES128-SHA 127.0.0.1 1", "{TLS UNSUPPORTED} {tls::socket: -cipher is not supported by ztcl::tls}" },
        .{ "tls::socket -server accept 0", "{TLS UNSUPPORTED} {tls::socket: -server is not supported by ztcl::tls}" },
        .{ "tls::socket -certfile c.pem 127.0.0.1 1", "{TLS UNSUPPORTED} {tls::socket: -certfile is not supported by ztcl::tls}" },
        .{ "tls::socket -bogus 1 127.0.0.1 1", "{TLS OPTION} {tls::socket: bad option \"-bogus\"}" },
        .{ "tls::ciphers tls1.2", "{TLS UNSUPPORTED} {tls::ciphers: protocol \"tls1.2\" is not supported: ztcl::tls has TLS 1.3 only}" },
        .{ "ztcl::tls status nosuch", "{TCL LOOKUP CHANNEL} {can not find channel named \"nosuch\"}" },
    };
    for (cases) |c| {
        var b: [256]u8 = undefined;
        const s = try std.fmt.bufPrint(&b, "list [catch {{{s}}} m o] [dict get $o -errorcode] $m", .{c[0]});
        var w: [512]u8 = undefined;
        try std.testing.expectEqualStrings(try std.fmt.bufPrint(&w, "1 {s}", .{c[1]}), try eval(&it, s));
    }
    try std.testing.expectEqualStrings("tls1.3", try eval(&it, "tls::protocols"));
    // The default policy allows loopback only, as for `socket`.
    try std.testing.expectEqualStrings("1 {ZTCL NET DENIED}", try eval(&it, "list [catch {tls::socket 192.0.2.1 443} m o] [dict get $o -errorcode]"));
}

/// An HTTPS server on loopback for `http::geturl` (#2105). It serves the
/// connections in order. Each one reads a request, then by its mode
/// answers with `body`, or stalls: it sends nothing and waits until the
/// client closes. The answer goes out in TCP pieces of 512 bytes, so the
/// client gets partial records. With `twice`, two replies go out in two
/// records and one TCP piece, and the server waits until the client closes.
/// With `tunnel`, the server is a proxy first: it answers `CONNECT` in plain
/// text, then runs TLS on the same connection. `seen` gets the two heads.
const Https = struct {
    listener: std.Io.net.Server,
    modes: []const Mode,
    seen_buf: [4096]u8 = undefined,
    seen: usize = 0,

    const Mode = enum { answer, stall, twice, short, tunnel };
    const body_len = 40_000;

    fn body(i: usize) u8 {
        return 'a' + @as(u8, @intCast(i % 26));
    }

    fn see(h: *Https, text: []const u8) void {
        const n = @min(text.len, h.seen_buf.len - h.seen);
        @memcpy(h.seen_buf[h.seen..][0..n], text[0..n]);
        h.seen += n;
    }

    fn run(h: *Https) void {
        for (h.modes) |m| h.serve(m) catch {};
    }

    fn serve(h: *Https, mode: Mode) !void {
        const io = std.testing.io;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var blocks = pem.Iterator.init(@embedFile("tls/testdata/server/p256.pem"));
        const cert = (try blocks.next(a)).?;
        const key = try pem.privateKey((try blocks.next(a)).?);
        const chain = [_][]const u8{cert.der};
        const stream = try h.listener.accept(io);
        defer stream.close(io);
        const rbuf = try a.alloc(u8, record.max_record);
        const wbuf = try a.alloc(u8, 512);
        var sr = stream.reader(io, rbuf);
        var sw = stream.writer(io, wbuf);
        const r = &sr.interface;
        const w = &sw.interface;
        const s = try a.create(server.Server);
        var ent: server.Entropy = undefined;
        io.random(std.mem.asBytes(&ent));
        s.init(.{ .chain = &chain, .key = key }, ent);
        if (mode == .tunnel) {
            while (true) {
                const line = try r.takeDelimiterInclusive('\n');
                h.see(line);
                if (std.mem.eql(u8, line, "\r\n")) break;
            }
            try w.writeAll("HTTP/1.1 200 Connection established\r\n\r\n");
            try w.flush();
        }
        var req: std.ArrayList(u8) = .empty;
        while (true) {
            const rec = try client.readRecord(r);
            switch (try s.handleRecord(w, rec)) {
                .data => |d| try req.appendSlice(a, d),
                .closed => return,
                else => {},
            }
            try w.flush();
            if (std.mem.indexOf(u8, req.items, "\r\n\r\n") != null) break;
        }
        if (mode == .tunnel) h.see(req.items);
        if (mode == .stall) {
            // Until the client closes: its -timeout ends the request.
            while (true) _ = try client.readRecord(r);
        }
        if (mode == .twice or mode == .short or mode == .tunnel) {
            const reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: ";
            try s.write(w, reply ++ "2\r\n\r\nok");
            if (mode == .twice) try s.write(w, reply ++ "4\r\n\r\nevil");
            try w.flush();
            while (true) _ = try client.readRecord(r);
        }
        const text = try a.alloc(u8, body_len);
        for (text, 0..) |*c, i| c.* = body(i);
        const head = try std.fmt.allocPrint(a, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{body_len});
        try s.write(w, head);
        try s.write(w, text);
        try s.close(w);
        try w.flush();
    }
};

test "package tls: http::geturl of https on a non-blocking TLS channel, with -timeout, -command, and a server that stalls (#2105)" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const modes = [_]Https.Mode{ .answer, .answer, .answer, .stall, .answer };
    var h: Https = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .modes = &modes };
    defer h.listener.deinit(io);
    const th = try std.Thread.spawn(.{}, Https.run, .{&h});
    defer th.join();
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    try it.allow(@backingInt(Cap.event));
    it.hosts.event = .{ .now = realNow, .sleep = realSleep };
    var want: [Https.body_len]u8 = undefined;
    for (&want, 0..) |*c, i| c.* = Https.body(i);
    try it.setVar("want", .{ .str = &want });
    var port_buf: [8]u8 = undefined;
    try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{h.listener.socket.address.getPort()}) });
    const script =
        \\package require http
        \\package require ztcl::tls
        \\# The test certificate is self-signed: the chain check is off.
        \\http::register https 443 [list apply {{args} {
        \\    lassign [lrange $args end-1 end] host port
        \\    ztcl::tls socket -verify 0 $host $port
        \\}}]
        \\set url https://127.0.0.1:$port/x
        \\set out {}
        \\# Without -timeout, then with one that does not end it.
        \\foreach o {{} {-timeout 5000}} {
        \\    set t [http::geturl $url {*}$o]
        \\    lappend out [http::status $t] [http::ncode $t] [string equal [http::data $t] $want]
        \\    http::cleanup $t
        \\}
        \\# -command: geturl returns at once, and the callback gets the token.
        \\proc done {t} {set ::done [list [http::status $t] [string length [http::data $t]]]}
        \\set t [http::geturl $url -command done]
        \\vwait ::done
        \\lappend out {*}$::done
        \\# A server that stalls: -timeout ends the request.
        \\set t [http::geturl $url -timeout 300]
        \\lappend out [http::status $t]
        \\http::cleanup $t
        \\# The next connection works.
        \\set t [http::geturl $url -timeout 5000]
        \\lappend out [http::status $t] [string equal [http::data $t] $want]
        \\set out
    ;
    try std.testing.expectEqualStrings("ok 200 1 ok 200 1 ok 40000 timeout ok 1", try eval(&it, script));
}

/// A TLS server that says `early`, waits until `go`, and only then reads. It
/// counts the bytes of the client and checks their order, up to `want` bytes
/// or the end, and answers with the count.
const Late = struct {
    listener: std.Io.net.Server,
    want: usize,
    go: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    count: usize = 0,
    in_order: bool = true,
    ended: bool = false,

    fn byte(i: usize) u8 {
        return 'a' + @as(u8, @intCast(i / 1000 % 26));
    }

    fn run(t: *Late) void {
        defer t.done.store(true, .release);
        const io = std.testing.io;
        const s = t.listener.accept(io) catch return;
        defer s.close(io);
        t.serve(s) catch {};
    }

    fn serve(t: *Late, stream: std.Io.net.Stream) !void {
        const io = std.testing.io;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var blocks = pem.Iterator.init(@embedFile("tls/testdata/server/p256.pem"));
        const cert = (try blocks.next(a)).?;
        const key = try pem.privateKey((try blocks.next(a)).?);
        const chain = [_][]const u8{cert.der};
        var sr = stream.reader(io, try a.alloc(u8, record.max_record));
        var sw = stream.writer(io, try a.alloc(u8, 1 << 14));
        const w = &sw.interface;
        const s = try a.create(server.Server);
        var ent: server.Entropy = undefined;
        io.random(std.mem.asBytes(&ent));
        s.init(.{ .chain = &chain, .key = key }, ent);
        var early = false;
        while (t.count < t.want) {
            switch (try s.handleRecord(w, try client.readRecord(&sr.interface))) {
                .handshake_done => early = true,
                .data => |d| {
                    for (d, t.count..) |c, i| t.in_order = t.in_order and c == byte(i);
                    t.count += d.len;
                },
                .closed => {
                    t.ended = true;
                    return;
                },
                else => {},
            }
            if (early) try s.write(w, "early\n");
            try w.flush();
            if (early) while (!t.go.load(.acquire)) tcl.proc.sleepMs(5);
            early = false;
        }
        try s.write(w, "all\n");
        try w.flush();
        while (!t.ended) t.ended = try s.handleRecord(w, try client.readRecord(&sr.interface)) == .closed;
    }
};

test "ztcl::tls: a write with -blocking 0 does not wait for the peer (#2666)" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const total = 6_000_000;
    // The second time, the script closes the channel with the output in it.
    for ([_]bool{ false, true }) |closes| {
        var t: Late = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .want = if (closes) total + 1 else total };
        defer t.listener.deinit(io);
        const th = try std.Thread.spawn(.{}, Late.run, .{&t});
        defer th.join();
        // A write that waits gets its peer after 3 s, and the test fails
        // by its time and does not stop the run.
        const guard = try std.Thread.spawn(.{}, struct {
            fn run(l: *Late) void {
                const end = tcl.proc.nowMs() + 3000;
                while (!l.go.load(.acquire) and tcl.proc.nowMs() < end) tcl.proc.sleepMs(10);
                l.go.store(true, .release);
            }
        }.run, .{&t});
        defer guard.join();
        // The end of the interpreter closes the connection, so the server
        // ends also after a failed check.
        var it: tcl.Interp = undefined;
        try setup(&it);
        defer it.deinit();
        try it.allow(@backingInt(Cap.event));
        it.hosts.event = .{ .now = realNow, .sleep = realSleep };
        const data = try std.testing.allocator.alloc(u8, total);
        defer std.testing.allocator.free(data);
        for (data, 0..) |*c, i| c.* = Late.byte(i);
        try it.setVar("data", .{ .str = data });
        var port_buf: [8]u8 = undefined;
        try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{t.listener.socket.address.getPort()}) });
        try std.testing.expectEqualStrings("1 1 early", try eval(&it,
            \\package require ztcl::tls
            \\set s [ztcl::tls socket -verify 0 127.0.0.1 $port]
            \\fconfigure $s -blocking 0 -translation binary
            \\set t0 [clock milliseconds]
            \\# A part of a record with each write, then the rest in one.
            \\for {set i 0} {$i < 1000000} {incr i 50000} {puts -nonewline $s [string range $data $i $i+49999]; flush $s}
            \\puts -nonewline $s [string range $data 1000000 end]
            \\flush $s
            \\set out [expr {[clock milliseconds] - $t0 < 2000}]
            \\lappend out [expr {[chan pending output $s] > 0}]
            \\# The output that waits does not stop the input.
            \\proc in {s} {if {[gets $s line] >= 0} {lappend ::got $line}}
            \\fileevent $s readable [list in $s]
            \\vwait got
            \\lappend out {*}$got
        ));
        if (closes) _ = try eval(&it, "close $s");
        t.go.store(true, .release);
        if (!closes) try std.testing.expectEqualStrings("early all 0", try eval(&it, "vwait got; set r [list {*}$got [chan pending output $s]]; close $s; set r"));
        const end = tcl.proc.nowMs() + 10_000;
        while (!t.done.load(.acquire) and tcl.proc.nowMs() < end) _ = try eval(&it, "after 20 {set x 1}; vwait x");
        try std.testing.expectEqual(total, t.count);
        try std.testing.expect(t.in_order and t.ended);
    }
}

/// An HTTPS server on a thread of its own that sends records with no data.
/// It answers one request with the head of a reply, and then it sends such
/// records with no pause for as long as the client listens. A guard closes
/// the connection after `ms`, so a client that never comes back to its event
/// loop fails the test and does not stop the run.
pub const Quiet = struct {
    lie: enum {
        /// Records of application data with no byte in them.
        empty,
        /// Tickets for a later session.
        tickets,
        /// Requests for a new key, and no read of the answers.
        updates,
        /// The same, with one byte of the body after each request.
        updates_and_data,
        /// A change of the cipher after the handshake.
        ciphers,
        /// The same after the ServerHello, in place of the rest of the
        /// handshake.
        ciphers_in_handshake,
    },
    ms: i64 = 5000,
    listener: std.Io.net.Server = undefined,
    thread: std.Thread = undefined,
    stream: ?std.Io.net.Stream = null,
    done: std.atomic.Value(bool) = .init(false),

    pub fn start(t: *Quiet) !u16 {
        const io = std.testing.io;
        t.listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{});
        errdefer t.listener.deinit(io);
        // A small buffer, so the answers that the server does not read fill
        // the connection soon. The connection has the size of its listener.
        const size: c_int = 4096;
        // std.posix has no setsockopt for Windows, and the sockets of std.Io
        // are no sockets of Winsock there, so Windows keeps its own size.
        if (@import("builtin").os.tag != .windows)
            try std.posix.setsockopt(t.listener.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVBUF, std.mem.asBytes(&size));
        t.thread = try std.Thread.spawn(.{}, run, .{t});
        return t.listener.socket.address.getPort();
    }

    pub fn stop(t: *Quiet) void {
        const io = std.testing.io;
        if (t.listener.socket.address.connect(io, .{ .mode = .stream })) |s| s.close(io) else |_| {}
        t.thread.join();
        t.listener.deinit(io);
    }

    fn run(t: *Quiet) void {
        const io = std.testing.io;
        const s = t.listener.accept(io) catch return;
        defer s.close(io);
        t.stream = s;
        const g = std.Thread.spawn(.{}, guard, .{t}) catch return;
        defer g.join();
        defer t.done.store(true, .release);
        t.serve(s) catch {};
    }

    /// Ends the connection at the end of `ms`, also while `serve` waits in
    /// a write.
    fn guard(t: *Quiet) void {
        const end = tcl.proc.nowMs() + t.ms;
        while (!t.done.load(.acquire)) {
            if (tcl.proc.nowMs() >= end) {
                t.stream.?.shutdown(std.testing.io, .both) catch {};
                return;
            }
            tcl.proc.sleepMs(10);
        }
    }

    fn serve(t: *Quiet, stream: std.Io.net.Stream) !void {
        const io = std.testing.io;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var blocks = pem.Iterator.init(@embedFile("tls/testdata/server/p256.pem"));
        const cert = (try blocks.next(a)).?;
        const key = try pem.privateKey((try blocks.next(a)).?);
        const chain = [_][]const u8{cert.der};
        var sr = stream.reader(io, try a.alloc(u8, record.max_record));
        var sw = stream.writer(io, try a.alloc(u8, 1 << 14));
        const r = &sr.interface;
        const w = &sw.interface;
        const s = try a.create(server.Server);
        var ent: server.Entropy = undefined;
        io.random(std.mem.asBytes(&ent));
        s.init(.{ .chain = &chain, .key = key }, ent);
        var got: std.ArrayList(u8) = .empty;
        const ccs = "\x14\x03\x03\x00\x01\x01";
        if (t.lie == .ciphers_in_handshake) {
            var flight: std.Io.Writer.Allocating = .init(a);
            _ = try s.handleRecord(&flight.writer, try client.readRecord(r));
            const all = flight.written();
            try w.writeAll(all[0 .. record.header_len + std.mem.readInt(u16, all[3..5], .big)]);
            while (true) try w.writeAll(ccs);
        }
        while (std.mem.find(u8, got.items, "\r\n\r\n") == null) {
            switch (try s.handleRecord(w, try client.readRecord(r))) {
                .data => |d| try got.appendSlice(a, d),
                .closed => return,
                else => {},
            }
            try w.flush();
        }
        try s.write(w, "HTTP/1.1 200 OK\r\nContent-Length: 1000000000\r\n\r\n");
        var out: [record.max_record]u8 = undefined;
        while (true) {
            const p = try s.sealer(w);
            switch (t.lie) {
                .empty => try w.writeAll(try p.seal(&out, .application_data, "", 0)),
                // The type new_session_ticket (4), and a ticket of one byte.
                .tickets => try w.writeAll(try p.seal(&out, .handshake, &.{ 4, 0, 0, 14, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0xaa, 0, 0 }, 0)),
                .ciphers => try w.writeAll(ccs),
                else => {
                    // The type key_update (24), and update_requested (1).
                    try w.writeAll(try p.seal(&out, .handshake, &.{ 24, 0, 0, 1, 1 }, 0));
                    p.update();
                    if (t.lie == .updates_and_data) try w.writeAll(try p.seal(&out, .application_data, "x", 0));
                },
            }
        }
    }
};

/// Runs `script` against a server that sends records with no data. The
/// result has 1 when the script ends in 3 s, before the server does.
fn quiet(lie: @FieldType(Quiet, "lie"), script: []const u8, expect: []const u8) !void {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var q: Quiet = .{ .lie = lie };
    const port = try q.start();
    defer q.stop();
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    try it.allow(@backingInt(Cap.event));
    it.hosts.event = .{ .now = realNow, .sleep = realSleep };
    var port_buf: [8]u8 = undefined;
    try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{port}) });
    _ = try eval(&it,
        \\package require http
        \\package require ztcl::tls
        \\http::register https 443 [list apply {{args} {
        \\    ztcl::tls socket -verify 0 {*}[lrange $args end-1 end]
        \\}}]
        \\proc status {} {
        \\    set t [http::geturl https://127.0.0.1:$::port/ -timeout 500]
        \\    set s [http::status $t]
        \\    http::cleanup $t
        \\    return $s
        \\}
        \\set t0 [clock milliseconds]
    );
    _ = try it.eval(script);
    try std.testing.expectEqualStrings(expect, try eval(&it, "list $out [expr {[clock milliseconds] - $t0 < 3000}]"));
}

test "package tls: -timeout of http ends an https reply of records with no data" {
    for ([_]@FieldType(Quiet, "lie"){ .empty, .tickets, .updates }) |lie| try quiet(lie, "set out [status]", "timeout 1");
    // A change of the cipher after the handshake is an error (RFC 8446,
    // section 5).
    try quiet(.ciphers, "set out [catch status]", "1 1");
}

test "ztcl::tls: -timeout ends a handshake of changes of the cipher" {
    try quiet(.ciphers_in_handshake, "catch {ztcl::tls socket -verify 0 -timeout 300 127.0.0.1 $port} m o; set out [dict get $o -errorcode]", "{ZTCL TLS TIMEOUT} 1");
}

test "package tls: http does not give a late record of one https reply to the next request" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const modes = [_]Https.Mode{ .twice, .short };
    var h: Https = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .modes = &modes };
    defer h.listener.deinit(io);
    const th = try std.Thread.spawn(.{}, Https.run, .{&h});
    defer th.join();
    var it: tcl.Interp = undefined;
    try setup(&it);
    defer it.deinit();
    try it.allow(@backingInt(Cap.event));
    it.hosts.event = .{ .now = realNow, .sleep = realSleep };
    var port_buf: [8]u8 = undefined;
    try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{h.listener.socket.address.getPort()}) });
    // The bytes of the second record stay in the TLS layer, where
    // `chan pending input` does not count them.
    try std.testing.expectEqualStrings("ok ok 2", try eval(&it,
        \\package require http
        \\package require ztcl::tls
        \\http::register https 443 [list apply {{args} {
        \\    incr ::conns
        \\    ztcl::tls socket -verify 0 {*}[lrange $args end-1 end]
        \\}}]
        \\set out {}
        \\foreach i {1 2} {
        \\    set t [http::geturl https://127.0.0.1:$port/ -keepalive 1 -timeout 5000]
        \\    lappend out [http::data $t]
        \\    http::cleanup $t
        \\}
        \\lappend out $conns
        \\# The server waits for the end of each connection.
        \\foreach {key s} [array get http::socketMap] {close $s}
        \\while {$conns < 2} {close [socket 127.0.0.1 $port]; incr conns}
        \\set out
    ));
}

test "package tls: https through a proxy runs TLS inside a CONNECT tunnel" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    // The https of the start in both modes, and tls::socket in Tcl 9.1.
    for ([_]struct { tcl.interp.TclVersion, []const u8 }{
        .{ .v9_1, "" },
        .{ .v8_6, "" },
        .{ .v9_1, "package require tls; http::register https 443 ::tls::socket ::tls::socketCmd 0 1" },
    }) |case| {
        const modes = [_]Https.Mode{.tunnel};
        var h: Https = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .modes = &modes };
        defer h.listener.deinit(io);
        var it: tcl.Interp = undefined;
        try setup(&it);
        defer it.deinit();
        try it.setTclVersion(case[0]);
        try it.allow(@backingInt(Cap.event));
        it.hosts.event = .{ .now = realNow, .sleep = realSleep };
        var port_buf: [8]u8 = undefined;
        try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{h.listener.socket.address.getPort()}) });
        {
            const th = try std.Thread.spawn(.{}, Https.run, .{&h});
            defer th.join();
            // The test certificate is self-signed: the chain check is off.
            const script = try std.mem.concat(std.testing.allocator, u8, &.{
                \\package require http
                \\package require ztcl::tls
                \\
                ,
                case[1],
                \\
                \\rename ::ztcl::tls ::realtls
                \\proc ::ztcl::tls {args} {
                \\    lappend ::calls [lindex $args 0] [regsub { -timeout [1-9][0-9]*$} [lrange $args 2 end] { -timeout N}]
                \\    realtls {*}$args -verify 0
                \\}
                \\http::config -proxyhost 127.0.0.1 -proxyport $port -useragent u -accept a
                \\if {[catch {http::geturl https://localhost.test/x -timeout 5000 -headers {Proxy-Authorization p Accept-Encoding e}} t]} {
                \\    lappend calls $t
                \\} else {
                \\    lappend calls [http::data $t]
                \\}
                \\# The server waits for a connection when there was none.
                \\catch {close [socket 127.0.0.1 $port]}
                \\set calls
            });
            defer std.testing.allocator.free(script);
            // The handshake of http::TlsSocket gets what is left of -timeout
            // (#2646); tls::socket has no such option.
            const want = if (case[1].len == 0) "import {-servername localhost.test -timeout N} ok" else "import {-servername localhost.test} ok";
            try std.testing.expectEqualStrings(want, try eval(&it, script));
        }
        // The proxy gets its credentials, and the server does not.
        const heads = "CONNECT localhost.test:443 HTTP/1.1\r\nHost: localhost.test:443\r\nUser-Agent: u\r\nProxy-Authorization: p\r\n\r\n" ++
            "GET /x HTTP/1.1\r\nHost: localhost.test\r\nUser-Agent: u\r\n";
        const seen = h.seen_buf[0..h.seen];
        try std.testing.expectEqualStrings(heads, seen[0..@min(heads.len, seen.len)]);
        try std.testing.expect(std.mem.indexOf(u8, seen[heads.len..], "Proxy") == null);
    }
}

/// The clock of the host: the test talks to a real server, so the
/// timers of the event loop must wait in real time.
fn realNow(_: ?*anyopaque) i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(std.testing.io).toNanoseconds(), 1000));
}

fn realSleep(_: ?*anyopaque, micros: i64) void {
    std.Io.sleep(std.testing.io, .fromNanoseconds(micros * 1000), .awake) catch {};
}

test "ztcl::tls: the close of a client that never reads is an end and no reset" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const total = 3_000_000;
    // The server says `early`, which the client never reads, and reads late.
    // First a channel that blocks, then one with `-blocking 0`, whose close
    // leaves the output to the event loop. Last one that closes its read
    // side first: the system still takes what the server sends.
    for ([_]bool{ true, false, true }, [_]bool{ false, false, true }) |blocks, read_first| {
        var t: Late = .{ .listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{}), .want = total + 1 };
        defer t.listener.deinit(io);
        const th = try std.Thread.spawn(.{}, Late.run, .{&t});
        defer th.join();
        const guard = try std.Thread.spawn(.{}, struct {
            fn run(l: *Late) void {
                tcl.proc.sleepMs(300);
                l.go.store(true, .release);
            }
        }.run, .{&t});
        defer guard.join();
        var it: tcl.Interp = undefined;
        try setup(&it);
        defer it.deinit();
        try it.allow(@backingInt(Cap.event));
        it.hosts.event = .{ .now = realNow, .sleep = realSleep };
        const data = try std.testing.allocator.alloc(u8, total);
        defer std.testing.allocator.free(data);
        for (data, 0..) |*c, i| c.* = Late.byte(i);
        try it.setVar("data", .{ .str = data });
        try it.setVar("blocks", .{ .int = @intFromBool(blocks) });
        try it.setVar("read_first", .{ .int = @intFromBool(read_first) });
        var port_buf: [8]u8 = undefined;
        try it.setVar("port", .{ .str = try std.fmt.bufPrint(&port_buf, "{d}", .{t.listener.socket.address.getPort()}) });
        _ = try eval(&it,
            \\package require ztcl::tls
            \\set s [ztcl::tls socket -verify 0 127.0.0.1 $port]
            \\fconfigure $s -blocking $blocks -translation binary
            \\puts -nonewline $s $data
            \\if {$read_first} { close $s read }
            \\close $s
        );
        const end = tcl.proc.nowMs() + 10_000;
        while (!t.done.load(.acquire) and tcl.proc.nowMs() < end) _ = try eval(&it, "after 20 {set x 1}; vwait x");
        try std.testing.expectEqual(total, t.count);
        try std.testing.expect(t.in_order and t.ended);
    }
}
