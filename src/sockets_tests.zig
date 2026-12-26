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

test "socket: a long queue of output comes in order, in each buffering mode" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // The records have lengths of 1 to 30,011 bytes, so the parts that go
    // out end at other places than the records. `close` comes while output
    // still waits, and the rest goes out behind it.
    try std.testing.expectEqualStrings("none 1 1 1 line 1 1 1 full 1 1 1", try evalStr(&it,
        \\proc more {s count} {
        \\    for {set k 0} {$k < $count} {incr k} {
        \\        set rec "[incr ::n] [string repeat [format %c [expr {97 + $::n % 26}]] [expr {$::n * 7919 % 30011}]]\n"
        \\        append ::all $rec
        \\        puts -nonewline $s $rec
        \\    }
        \\}
        \\set out {}
        \\foreach mode {none line full} {
        \\    set srv [socket -server {apply {{c a p} {set ::s $c}}} -myaddr 127.0.0.1 0]
        \\    set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        \\    vwait ::s
        \\    fconfigure $s -blocking 0 -translation binary -buffering $mode
        \\    fconfigure $c -blocking 0 -translation binary
        \\    set n 0; set all {}; set got {}; set waits 0; set wrong 0; set done 0
        \\    # The two sockets hold some MiB, so the writer goes on until it waits.
        \\    while {[chan pending output $s] < 6000000} {more $s 20}
        \\    fileevent $c readable {
        \\        append got [read $c 70001]
        \\        if {[eof $c]} {set done 1; return}
        \\        if {$s ne "" && [incr waits] % 8 == 0} {
        \\            if {$waits < 40} {more $s 3} else {close $s; set s ""}
        \\        }
        \\        if {$s ne "" && [string length $got] + [chan pending output $s] > [string length $all]} {incr wrong}
        \\    }
        \\    vwait done
        \\    lappend out $mode [expr {$got eq $all}] [expr {$wrong == 0}] [expr {[string length $all] > 3000000}]
        \\    close $c; close $srv
        \\}
        \\set out
    ));
}

/// A server end `s` and a client end `c`, both with no block.
const pair =
    \\proc pair {} {
    \\    global s c srv
    \\    set srv [socket -server {apply {{c a p} {set ::s $c}}} -myaddr 127.0.0.1 0]
    \\    set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
    \\    vwait ::s
    \\    foreach ch [list $s $c] {fconfigure $ch -blocking 0 -translation binary -buffering none}
    \\}
    \\pair
    \\set d [string repeat x 1048576]
    \\
;

fn paired(script: []const u8, expect: []const u8) !void {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.trueEvents(&it);
    _ = try it.eval(pair);
    try std.testing.expectEqualStrings(expect, try evalStr(&it, script));
}

test "socket: the output that waits goes out after the writable script is gone" {
    try paired(
        \\for {set i 0} {$i < 24} {incr i} {puts -nonewline $s $d}
        \\set waits [expr {[chan pending output $s] > 0}]
        \\fileevent $s writable {set x 1}
        \\fileevent $s writable {}
        \\set got 0
        \\fileevent $c readable {if {[incr got [string length [read $c 262144]]] >= 24 * 1048576} {set done all}}
        \\after 20000 {set done late}
        \\vwait done
        \\list $waits $done $got [chan pending output $s]
    , "1 all 25165824 0");
}

test "socket: no writable event comes while output waits" {
    try paired(
        \\set n 0; set most 0; set got 0
        \\fileevent $s writable {
        \\    puts -nonewline $s $d
        \\    set most [expr {max($most, [chan pending output $s])}]
        \\    if {[incr n] == 24} {fileevent $s writable {}}
        \\}
        \\# A reader that is slower than the writer.
        \\fileevent $c readable {if {[incr got [string length [read $c 65536]]] >= 24 * 1048576} {set done all}}
        \\after 20000 {set done late}
        \\vwait done
        \\list $n $done $got [expr {$most <= 1048576}]
    , "24 all 25165824 1");
}

test "socket: output with no flush stays in the buffer, as in Tcl" {
    try paired(
        \\fconfigure $s -buffering full
        \\fileevent $s readable {set y 1}
        \\set got {}; fileevent $c readable {append got [read $c]}
        \\proc wait {} {after 50 {set ::go 1}; vwait ::go}
        \\puts -nonewline $s abc; wait
        \\set out [list $got [chan pending output $s]]
        \\# The clock of the test moves only while the loop sleeps.
        \\set w 0; fileevent $s writable {if {[incr w] == 5} {set ::go 1}}; vwait ::go
        \\lappend out $got $w
        \\fileevent $s writable {}; wait
        \\lappend out $got [chan pending output $s]
        \\flush $s; wait
        \\lappend out $got [chan pending output $s]
    , "{} 3 {} 5 {} 3 abc 0");
}

test "socket: a small write after a flush that could not end leaves no flushed byte behind" {
    // Pieces go out until the two sockets are full and a part of a piece
    // waits. The reader makes room with no event loop in between, so the write
    // of `y` sends the whole buffers itself. tclsh 8.6.16 gives the same.
    try paired(
        \\fconfigure $s -buffering full
        \\set all 0; set n 0
        \\while {[chan pending output $s] < 5000} {puts -nonewline $s [string repeat x 65999]; flush $s; incr all 65999}
        \\while {[set k [string length [read $c 1000000]]] > 0} {incr n $k}
        \\puts -nonewline $s y; incr all
        \\fileevent $c readable {if {[incr n [string length [read $c]]] == $all} {set go all}}
        \\after 5000 {set go late}; vwait go
        \\list $go [expr {$all - $n}] [chan pending output $s]
    , "all 0 0");
}

test "a new socket writes crlf, not lf, as in Tcl (io-17)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try std.testing.expectEqualStrings("{auto crlf} {auto crlf}", try it.str(try it.eval(
        \\set S [socket -server {apply {{c h p} {set ::srv $c}}} -myaddr 127.0.0.1 0]
        \\set k [socket 127.0.0.1 [lindex [fconfigure $S -sockname] 2]]
        \\vwait srv
        \\set a [fconfigure $k -translation]
        \\set b [fconfigure $::srv -translation]
        \\close $k; close $::srv; close $S
        \\list $a $b
    )));
}

test "a local socket is no network socket, so a standard channel on it writes lf" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const sys = tcl.sys;
    const l = switch (sys.listenAt(.{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) }, false)) {
        .fd => |fd| fd,
        .err => return error.NoSocket,
    };
    defer sys.close(l);
    try std.testing.expect(sys.isNetSocket(l));
    var sp: [2]std.posix.fd_t = undefined;
    // On Linux the tests link no libc.
    if (@import("builtin").os.tag == .linux) {
        const linux = std.os.linux;
        try std.testing.expectEqual(@as(usize, 0), linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &sp));
    } else try std.testing.expectEqual(0, std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &sp));
    defer for (sp) |fd| sys.close(fd);
    // It has a name for getsockname, and still no address of a network.
    try std.testing.expect(sys.sockName(sp[0]) != null);
    try std.testing.expect(!sys.isNetSocket(sp[0]));
}
