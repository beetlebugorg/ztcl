//! Tests of `ztcl::socket udp` (src/udp.zig) and of the package `udp`.
//!
//! Each test stays on the loopback addresses of the machine. The
//! multicast test joins a group on the loopback interface and skips
//! when the system refuses the join.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const C = tcl.interp.Capability;
const t = std.testing;
const ev = @import("testkit.zig").eval;

const on = tcl.sys.supported and (builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .windows);

fn open(it: *tcl.Interp) !void {
    try it.init(t.allocator);
    try it.allow(@backingInt(C.socket) | @backingInt(C.channels) | @backingInt(C.event));
}

/// The message of an error of `script`.
fn failure(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |_| return error.NoError else |_| return it.str(it.result);
}

test "ztcl::socket and the package udp are absent by default" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try t.expectEqualStrings("0", try ev(&it, "llength [info commands ::ztcl::socket]"));
    try it.allow(@backingInt(C.package));
    try t.expect(std.mem.indexOf(u8, try failure(&it, "package require udp"), "socket") != null);
    // A child of an interp with the capability has none.
    var it2: tcl.Interp = undefined;
    try open(&it2);
    defer it2.deinit();
    try it2.allow(@backingInt(C.interp));
    try t.expectEqualStrings("1", try ev(&it2, "llength [info commands ::ztcl::socket]"));
    try t.expectEqualStrings("0", try ev(&it2, "interp create -safe c; c eval {llength [info commands ::ztcl::socket]}"));
}

test "a UDP channel sends and receives datagrams on loopback" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try open(&it);
    defer it.deinit();
    _ = try ev(&it,
        \\set s [ztcl::socket udp]
        \\set t [ztcl::socket udp 127.0.0.1 [fconfigure $s -myport]]
        \\fconfigure $s -translation binary
        \\fconfigure $t -translation binary -buffering none
        \\puts -nonewline $t hello
    );
    try t.expectEqualStrings("hello", try ev(&it, "read $s 5"));
    try t.expectEqualStrings("1", try ev(&it, "expr {[fconfigure $s -peer] eq [list 127.0.0.1 [fconfigure $t -myport]]}"));
    // One flush is one datagram.
    _ = try ev(&it, "fconfigure $s -remote [list 127.0.0.1 [fconfigure $t -myport]]; puts -nonewline $s abc; puts -nonewline $s def; flush $s");
    // A blocking read waits for the datagram: on a busy host it can come
    // after the flush returns (ztcl#2389).
    try t.expectEqualStrings("abcdef", try ev(&it, "read $t 6"));
    try t.expectEqualStrings("0", try ev(&it, "fconfigure $t -blocking 0; string length [read $t]"));
    try t.expectEqualStrings("-blocking -buffering -buffersize -encoding -eofchar -translation -broadcast -dropped -family -mcastgroups -mcastloop -myport -peer -remote -ttl", try ev(&it, "dict keys [fconfigure $s]"));
    try t.expectEqualStrings("inet 0 {}", try ev(&it, "list [fconfigure $s -family] [fconfigure $s -dropped] [fconfigure $s -mcastgroups]"));
    _ = try ev(&it, "fconfigure $s -ttl 7 -broadcast 1");
    try t.expectEqualStrings("7 1", try ev(&it, "list [fconfigure $s -ttl] [fconfigure $s -broadcast]"));
    // A read with no datagram waiting gives nothing.
    try t.expectEqualStrings("0", try ev(&it, "fconfigure $s -blocking 0; string length [read $s]"));
    _ = try ev(&it, "close $s; close $t");
}

test "the errors of ztcl::socket udp" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try open(&it);
    defer it.deinit();
    try t.expectEqualStrings("bad type \"tcp\": must be udp", try failure(&it, "ztcl::socket tcp"));
    try t.expectEqualStrings("bad option \"-x\": must be -family, -myaddr, -myport, or -reuseaddr", try failure(&it, "ztcl::socket udp -x 1"));
    try t.expectEqualStrings("bad family \"ip\": must be inet or inet6", try failure(&it, "ztcl::socket udp -family ip"));
    try t.expectEqualStrings("wrong # args: should be \"ztcl::socket udp ?-family inet|inet6? ?-myaddr addr? ?-myport port? ?-reuseaddr boolean? ?host port?\"", try failure(&it, "ztcl::socket udp 127.0.0.1"));
    _ = try ev(&it, "set s [ztcl::socket udp]");
    try t.expectEqualStrings("error flushing \"sock0\": destination address required", try failure(&it, "puts $s x; flush $s"));
    try t.expectEqualStrings("POSIX EDESTADDRREQ {destination address required}", try ev(&it, "set errorCode"));
    _ = try ev(&it, "fconfigure $s -remote {127.0.0.1 9}");
    try t.expectEqualStrings("error flushing \"sock0\": message too long", try failure(&it, "puts -nonewline $s [string repeat x 65508]; flush $s"));
    try t.expectEqualStrings("option \"-peer\" is read only", try failure(&it, "fconfigure $s -peer {127.0.0.1 1}"));
    try t.expect(std.mem.startsWith(u8, try failure(&it, "fconfigure $s -bogus"), "bad option \"-bogus\": should be one of -blocking,"));
    try t.expectEqualStrings("couldn't set -mcastadd: \"127.0.0.1\" is not a multicast address", try failure(&it, "fconfigure $s -mcastadd 127.0.0.1"));
    // The default policy allows no group.
    try t.expectEqualStrings("couldn't set -mcastadd: the network policy does not allow the group \"239.255.0.7\"", try failure(&it, "fconfigure $s -mcastadd 239.255.0.7"));
    try t.expectEqualStrings("ZTCL NET DENIED", try ev(&it, "set errorCode"));
    try t.expect(std.mem.indexOf(u8, try failure(&it, "fconfigure $s -remote {192.0.2.1 53}"), "network policy") != null);
    _ = try ev(&it, "close $s");
    // The count of UDP channels has a limit.
    _ = try ev(&it, "for {set i 0} {$i < 64} {incr i} {lappend all [ztcl::socket udp]}");
    try t.expectEqualStrings("couldn't open socket: an interpreter has at most 64 UDP sockets", try failure(&it, "ztcl::socket udp"));
    _ = try ev(&it, "foreach c $all {close $c}");
}

test "a datagram from a sender that the policy refuses is dropped" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try open(&it);
    defer it.deinit();
    it.hosts.net = .any;
    _ = try ev(&it,
        \\set r [ztcl::socket udp -myaddr 127.0.0.1]
        \\set ok [ztcl::socket udp -myaddr 127.0.0.1]
        \\set bad [ztcl::socket udp -myaddr 127.0.0.1]
        \\foreach c [list $r $ok $bad] {fconfigure $c -translation binary -buffering none}
        \\foreach c [list $ok $bad] {fconfigure $c -remote [list 127.0.0.1 [fconfigure $r -myport]]}
    );
    const rule = try ev(&it, "return allow=127.0.0.1:[fconfigure $r -myport],127.0.0.1:[fconfigure $ok -myport]");
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), rule)).?;
    _ = try ev(&it, "puts -nonewline $bad no; puts -nonewline $ok yes");
    try t.expectEqualStrings("yes", try ev(&it, "read $r 3"));
    try t.expectEqualStrings("1", try ev(&it, "fconfigure $r -dropped"));
}

test "a UDP channel joins a multicast group on loopback" {
    if (!on or builtin.os.tag != .linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try open(&it);
    defer it.deinit();
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.0/8,239.255.0.0/16,0.0.0.0")).?;
    _ = try ev(&it,
        \\set r [ztcl::socket udp -myaddr 0.0.0.0 -reuseaddr 1]
        \\fconfigure $r -translation binary
    );
    if (it.eval("fconfigure $r -mcastadd {239.255.0.7 127.0.0.1}")) |_| {} else |_| return error.SkipZigTest;
    try t.expectEqualStrings("{239.255.0.7 127.0.0.1}", try ev(&it, "fconfigure $r -mcastgroups"));
    _ = try ev(&it,
        \\set s [ztcl::socket udp]
        \\fconfigure $s -translation binary -buffering none -mcastif 127.0.0.1 -mcastloop 1 -ttl 1
        \\fconfigure $s -remote [list 239.255.0.7 [fconfigure $r -myport]]
        \\puts -nonewline $s multi
    );
    try t.expectEqualStrings("multi", try ev(&it, "read $r 5"));
    _ = try ev(&it, "fconfigure $r -mcastdrop {239.255.0.7 127.0.0.1}");
    try t.expectEqualStrings("", try ev(&it, "fconfigure $r -mcastgroups"));
}

test "the package udp gives the commands of tcludp" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try open(&it);
    defer it.deinit();
    try it.allow(@backingInt(C.package));
    _ = try ev(&it,
        \\package require udp
        \\set s [udp_open]
        \\set c [udp_open]
        \\fconfigure $s -translation binary
        \\fconfigure $c -translation binary -buffering none
        \\udp_conf $c 127.0.0.1 [udp_conf $s -myport]
        \\puts -nonewline $c ping
    );
    try t.expectEqualStrings("ping", try ev(&it, "read $s 4"));
    try t.expectEqualStrings("127.0.0.1", try ev(&it, "lindex [udp_conf $s -peer] 0"));
    try t.expectEqualStrings("wrong # args: should be \"udp_open ?localport? ?reuse? ?ipv6?\"", try failure(&it, "udp_open x"));
}

test "a time limit ends a read that drops a datagram and waits for the next one" {
    if (!on or !tcl.fsroot.supported) return error.SkipZigTest;
    const clock = struct {
        fn now(_: ?*anyopaque) i64 {
            return @intCast(@divFloor(std.Io.Clock.real.now(t.io).toNanoseconds(), 1000));
        }
    };
    var it: tcl.Interp = undefined;
    try open(&it);
    defer it.deinit();
    try it.allow(@backingInt(C.interp) | @backingInt(C.clock) | @backingInt(C.file));
    it.hosts.clock = .{ .now = clock.now };
    it.hosts.net = .any;
    // A child gets its channel commands with the files of its parent.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    _ = try ev(&it,
        \\set r [ztcl::socket udp -myaddr 127.0.0.1]
        \\set bad [ztcl::socket udp -myaddr 127.0.0.1]
        \\fconfigure $bad -translation binary -buffering none -remote [list 127.0.0.1 [fconfigure $r -myport]]
    );
    const rule = try ev(&it, "return allow=127.0.0.1:[fconfigure $r -myport]");
    it.hosts.net = (try tcl.sock.parsePolicy(it.alloc(), rule)).?;
    try t.expectEqualStrings("1 {time limit exceeded}", try ev(&it,
        \\interp create k
        \\interp transfer {} $r k
        \\puts -nonewline $bad no
        \\set end [expr {[clock milliseconds] + 300}]
        \\interp limit k time -seconds [expr {$end / 1000}] -milliseconds [expr {$end % 1000}]
        \\list [catch {k eval [list read $r 3]} m] $m
    ));
}
