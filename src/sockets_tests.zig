//! Tests of sockets: the network policy, the loopback rule, and the
//! options.
//!
//! dns_tests.zig and udp_tests.zig have names and datagrams.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const evalStr = testkit.evalStr;

test "socket accepts only loopback addresses by default" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    for ([_][]const u8{
        "socket example.com 80",         "socket 192.0.2.1 80",                   "socket 10.0.0.1 80",
        "socket 0.0.0.0 80",             "socket ::ffff:192.0.2.1 80",            "socket -server x -myaddr 0.0.0.0 0",
        "socket -server x -myaddr :: 0", "socket -myaddr 192.0.2.1 localhost 80", "socket 127.0.0.1.example.com 80",
    }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("opened: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    const script =
        \\proc accept {s a p} {set ::peer $a; fileevent $s readable [list echo $s]}
        \\proc echo {s} {if {[gets $s line] < 0} {close $s; set ::ended 1; return}; puts $s "got $line"; flush $s}
        \\set srv [socket -server accept 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        \\puts $c hello; flush $c
        \\fileevent $c readable {set reply [gets $c]}
        \\vwait reply
        \\close $c; vwait ended; close $srv
        \\list $peer $reply [lindex [chan names] end]
    ;
    try std.testing.expectEqualStrings("127.0.0.1 {got hello} stdout", try it.str(try it.eval(script)));
}

test "the network policy of socket: allowlist, ranges, ports, and peers" {
    const sock = tcl.sock;
    const sys = tcl.sys;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lo4 = sys.parseAddr("127.0.0.1").?;
    const lo6 = sys.parseAddr("::1").?;
    const out4 = sys.parseAddr("192.0.2.7").?;
    const out6 = sys.parseAddr("2001:db8::7").?;
    // The default allows only loopback addresses.
    try std.testing.expect(sock.permits(.loopback, lo4, 80, null));
    try std.testing.expect(sock.permits(.loopback, lo6, 80, null));
    try std.testing.expect(sock.permits(.loopback, sys.parseAddr("127.9.9.9").?, 80, null));
    try std.testing.expect(!sock.permits(.loopback, out4, 80, "localhost"));
    try std.testing.expect(!sock.permits(.loopback, out6, 80, null));
    try std.testing.expect(!sock.permits(.loopback, sys.parseAddr("0.0.0.0").?, 80, null));
    try std.testing.expect(sock.permits(.any, out4, 1, null));
    // A list: a range with ports, one address, an IPv6 range, a host.
    const p = (try sock.parsePolicy(a, "allow=192.0.2.0/24:80-90,10.1.2.3,[2001:db8::]/32:443,example.test:8080")).?;
    try std.testing.expect(sock.permits(p, out4, 80, null));
    try std.testing.expect(sock.permits(p, out4, 90, null));
    try std.testing.expect(!sock.permits(p, out4, 91, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("192.0.3.7").?, 80, null));
    try std.testing.expect(sock.permits(p, sys.parseAddr("10.1.2.3").?, 5, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("10.1.2.4").?, 5, null));
    try std.testing.expect(sock.permits(p, out6, 443, null));
    try std.testing.expect(!sock.permits(p, out6, 80, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("2001:db9::7").?, 443, null));
    // A host rule allows the addresses of that name only, and only
    // for a connection that the script made with the name.
    try std.testing.expect(sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, "Example.Test"));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, "other.test"));
    // A pattern `*.SUFFIX` allows each name below SUFFIX, not SUFFIX.
    const w = (try sock.parsePolicy(a, "allow=*.example.test:443")).?;
    try std.testing.expect(sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "api.Example.test"));
    try std.testing.expect(sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "a.b.example.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "example.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "badexample.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 80, "api.example.test"));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, null));
    try std.testing.expect(!sock.permits(p, lo4, 80, null));
    try std.testing.expect((try sock.parsePolicy(a, "allow=1.2.3.4/40")) == null);
    try std.testing.expect((try sock.parsePolicy(a, "everything")) == null);
    try std.testing.expect(sys.parseAddr("1.2.3") == null);
    try std.testing.expect(sys.parseAddr("1::2::3") == null);
    try std.testing.expect(sys.parseAddr("256.1.1.1") == null);
}

test "Windows sockets keep the rules of sys.zig" {
    if (@import("builtin").os.tag != .windows or !tcl.sys.supported) return error.SkipZigTest;
    const sys = tcl.sys;
    const a = std.testing.allocator;
    const v4: sys.Addr = sys.parseAddr("127.0.0.1").?;
    const srv = sys.listenAt(v4, false).fd;
    defer sys.close(srv);
    try std.testing.expect(!sys.win.inheritable(srv));
    var to = sys.sockName(srv).?;
    to.bytes = v4.bytes;
    const client = sys.connectTo(to, null, true).fd;
    defer sys.close(client);
    try std.testing.expect(!sys.win.inheritable(client));
    var wants = [_]sys.Want{.{ .fd = srv, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    const got = sys.accept(srv).?;
    defer sys.close(got.fd);
    try std.testing.expect(!sys.win.inheritable(got.fd));
    try std.testing.expectEqual(sys.sockName(client).?.port, got.peer.port);
    try std.testing.expectEqual(to.port, sys.peerName(client).?.port);
    try std.testing.expectEqual(@as(usize, 2), sys.write(client, "hi").n);
    wants = .{.{ .fd = got.fd, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    var buf: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), sys.read(got.fd, &buf).n);
    try std.testing.expectEqualStrings("hi", buf[0..2]);
    // With no data, a socket that does not block gives `.again`.
    sys.setBlocking(got.fd, false);
    try std.testing.expect(sys.read(got.fd, &buf) == .again);
    sys.setBlocking(got.fd, true);
    try std.testing.expect(sys.seek(got.fd, 0, 0) == .err);
    // A closed peer is ready, and its read is the end of the data.
    sys.shutdown(client, 1);
    wants = .{.{ .fd = got.fd, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    try std.testing.expectEqual(@as(usize, 0), sys.read(got.fd, &buf).n);
    // An IPv6 socket has no IPv4 side, on a machine with IPv6.
    switch (sys.listenAt(sys.parseAddr("::1").?, false)) {
        .fd => |six| {
            defer sys.close(six);
            try std.testing.expect(sys.win.v6Only(six));
        },
        .err => {},
    }
    // A failed connect that does not wait reports once.
    const gone = sys.listenAt(v4, false).fd;
    var closed = sys.sockName(gone).?;
    closed.bytes = v4.bytes;
    sys.close(gone);
    const late = sys.connectTo(closed, null, false).fd;
    defer sys.close(late);
    wants = .{.{ .fd = late, .write = true }};
    sys.poll(a, &wants, 10000);
    try std.testing.expect(wants[0].can_write);
    try std.testing.expectEqualStrings("ECONNREFUSED", sys.connectError(late).?.name);
    try std.testing.expect(sys.connectError(late) == null);
    // That socket has no peer, so a read is an error.
    try std.testing.expectEqualStrings("ENOTCONN", sys.read(late, &buf).err.name);
}

test "socket refuses a blocked address and closes a blocked peer" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket) | @backingInt(cap.interp));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // macOS has no 127.0.0.2 without an alias on the loopback device.
    if (@import("builtin").os.tag != .linux) {
        it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.1")).?;
        try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [catch {socket ::1 9}] [catch {socket -server x -myaddr ::1 0}]")));
        try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {socket ::1 9}; set errorCode")));
        _ = try it.eval(
            \\set got none
            \\set srv [socket -server {apply {{s a p} {set ::got $a; close $s}}} -myaddr 127.0.0.1 0]
            \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        );
        // The policy no longer has the peer, so the server closes it and
        // the accept command does not run.
        it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=::1")).?;
        const mac_script =
            \\fconfigure $c -blocking 0
            \\set n 0
            \\while {![eof $c] && [incr n] < 20000} {update; read $c}
            \\set end [eof $c]
            \\close $c; close $srv
            \\list $got $end
        ;
        try std.testing.expectEqualStrings("none 1", try it.str(try it.eval(mac_script)));
        return;
    }
    // The list allows the address 127.0.0.2 and no other address. A
    // name that gives another address is refused: `localhost` gives
    // 127.0.0.1 and ::1.
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.2")).?;
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("list [catch {socket localhost 9}] [catch {socket 127.0.0.1 9}] [catch {socket -server x -myaddr 127.0.0.1 0}]")));
    try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {socket localhost 9}; set errorCode")));
    // A child has the same policy.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("interp create c; c eval {catch {socket 127.0.0.1 9}}")));
    // The server listens on the allowed address. The peer of the
    // connection is 127.0.0.1, so the server closes it and the accept
    // command does not run.
    const script =
        \\set got none
        \\set srv [socket -server {apply {{s a p} {set ::got $a; close $s}}} -myaddr 127.0.0.2 0]
        \\set c [socket 127.0.0.2 [lindex [fconfigure $srv -sockname] 2]]
        \\update
        \\set end [read $c]
        \\close $c; close $srv
        \\list $got [string length $end]
    ;
    try std.testing.expectEqualStrings("none 0", try it.str(try it.eval(script)));
}

// ---- The collector ----

test "fconfigure -nodelay and -keepalive of a socket in Tcl 9 (TIP 344), and the order of the options" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    _ = try it.eval(
        \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
    );
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -profile -translation -peername -sockname -keepalive -nodelay", try evalStr(&it, "dict keys [fconfigure $c]"));
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -profile -translation -sockname -keepalive -nodelay", try evalStr(&it, "dict keys [fconfigure $srv]"));
    try std.testing.expectEqualStrings("0 0 1 1 1", try evalStr(&it, "list [fconfigure $c -nodelay] [fconfigure $c -keepalive] [fconfigure $c -nodelay 1; fconfigure $c -nodelay] [fconfigure $c -keep yes; fconfigure $c -keepalive] [fconfigure $c -nod]"));
    try std.testing.expectEqualStrings("{expected boolean value but got \"x\"} {bad option \"-bogus\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -keepalive, or -nodelay} {bad option \"-bogus\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -connecting, -keepalive, -nodelay, -peername, or -sockname}", try evalStr(&it,
        \\lmap s {{fconfigure $c -nodelay x} {fconfigure $c -bogus 1} {fconfigure $srv -bogus}} { catch $s m; set m }
    ));
    _ = try it.eval("close $c; close $srv");
    // Tcl 8.6 has neither, and -translation comes before -peername.
    try it.setTclVersion(.v8_6);
    _ = try it.eval(
        \\set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
    );
    try std.testing.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -translation -peername -sockname", try evalStr(&it, "dict keys [fconfigure $c]"));
    try std.testing.expectEqualStrings("bad option \"-nodelay\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -translation, -connecting, -peername, or -sockname", try evalStr(&it, "catch {fconfigure $srv -nodelay} m; set m"));
    // A server has no peer: the error of the system, with its code.
    try std.testing.expectEqualStrings("{can't get peername: socket is not connected} {POSIX ENOTCONN {socket is not connected}}", try evalStr(&it, "catch {fconfigure $srv -peername} m o; list $m [dict get $o -errorcode]"));
    _ = try it.eval("close $c; close $srv");
}
