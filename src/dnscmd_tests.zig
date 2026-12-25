//! Tests of `ztcl::dns resolve` (`dnscmd.zig`, ztcl#2598) with the name
//! server on loopback of `dns_tests.zig`: the rules of `dns:`, the forms
//! of a result, the waits, and the end of an interpreter during a query.
//! No test sends a packet off the machine.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const kit = @import("dns_tests.zig");
const sys = tcl.sys;
const dns = tcl.dns;
const sock = tcl.sock;
const t = std.testing;
const ev = @import("testkit.zig").eval;

const on = sys.supported and (builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .windows);

/// A server and an interpreter with the module and the event loop.
const Bed = struct {
    s: kit.Server = .{ .fd = undefined, .addr = undefined },
    it: tcl.Interp = undefined,

    fn start(b: *Bed, policy: []const u8) !void {
        if (!on) return error.SkipZigTest;
        try b.s.start();
        errdefer b.s.end();
        try kit.testInterp(&b.it, &b.s, policy);
        b.it.hosts.event = .{ .now = kit.evNow, .sleep = kit.evSleep };
        try b.it.allow(@backingInt(tcl.interp.Capability.interp));
        _ = try ev(&b.it, "package require ztcl::dns; proc got {args} {lappend ::got $args}; set ::got {}");
    }

    fn end(b: *Bed) void {
        b.it.deinit();
        b.s.end();
    }

    fn net(b: *Bed, policy: []const u8) !void {
        b.it.hosts.net = (try sock.parsePolicy(b.it.alloc(), policy)).?;
    }

    fn asked(b: *Bed) u32 {
        return b.s.queries.load(.monotonic);
    }

    fn expect(b: *Bed, want: []const u8, script: []const u8) !void {
        try t.expectEqualStrings(want, try ev(&b.it, script));
    }
};

test "dns: resolve needs the capability socket, and a child gets no more than its parent" {
    if (!on) return error.SkipZigTest;
    {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try t.expectEqualStrings("{module \"ztcl::dns\" needs the capability socket} {} {}", try ev(&it, "catch {package require ztcl::dns} m; list $m [info commands ::ztcl::dns] [info commands ::ztcl::dns::*]"));
    }
    var b: Bed = .{};
    try b.start("allow=dns:a.example.test");
    defer b.end();
    // A child with the socket has the rules of its parent.
    try b.expect("192.0.2.10 {ZTCL NET DENIED} {ZTCL NET DENIED}",
        \\interp create kid
        \\kid eval {
        \\    package require ztcl::dns
        \\    set r [ztcl::dns resolve -type A a.example.test]
        \\    catch {ztcl::dns resolve c.example.test} m o
        \\    lappend r [dict get $o -errorcode]
        \\    catch {socket a.example.test 80} m o
        \\    lappend r [dict get $o -errorcode]
        \\}
    );
    try t.expectEqual(@as(u32, 1), b.asked());
    // A safe child has no socket, so it has no module.
    try b.expect("1 {}", "interp create -safe box; list [catch {box eval {package require ztcl::dns}}] [box eval {info commands ::ztcl::dns::*}]");
}

test "dns: the text of a rule of dns:" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "dns:", "dns:.", "dns:*.", "dns:**", "dns:*.*", "dns:*.*.test", "dns:a.*.test", "dns:a..test", "dns:a.test..", "dns:a.test:80", "dns:10.0.0.1", "dns:10.0.0.1.", "dns:*.10.0.0.1", "dns:10.0.0.0/8", "dns:[::1]", "dns:::1", "dns:in:a.test", "in:dns:a.test", "dns:dns:a.test", "dns:a b", "dns:99999" }) |bad| {
        const p = try sock.parsePolicy(a, try std.mem.concat(a, u8, &.{ "allow=", bad }));
        if (p != null) {
            std.debug.print("a policy: {s}\n", .{bad});
            return error.TestUnexpectedResult;
        }
    }
    const p = (try sock.parsePolicy(a, "allow=dns:Wall.Example.test,dns:*.corp.test.,host.test:443,in:10.0.0.0/8")).?;
    for ([_][]const u8{ "wall.example.test", "WALL.example.TEST.", "a.corp.test", "a.b.corp.test.", "host.test", "host.test." }) |x| try t.expect(sock.lookupRule(p, x));
    for ([_][]const u8{ "example.test", "x.wall.example.test", "corp.test", "badcorp.test", "corp.test.", "10.0.0.1", "" }) |x| try t.expect(!sock.lookupRule(p, x));
    // A rule of dns: matches no connection, server, or lookup of socket.
    const every = (try sock.parsePolicy(a, "allow=dns:*,dns:*.test,dns:a.test")).?;
    try t.expect(sock.lookupRule(every, "any.name"));
    for ([_][]const u8{ "127.0.0.1", "0.0.0.0", "192.0.2.10", "::", "::1" }) |x| for ([_]?[]const u8{ null, "a.test", "*", "dns", "" }) |host| for ([_]u16{ 0, 53, 80, 65535 }) |port| {
        try t.expect(!sock.permits(every, sys.parseAddr(x).?, port, host));
        try t.expect(!sock.permitsIn(every, sys.parseAddr(x).?, port, host));
        if (host) |h| try t.expect(!sock.hostRule(every, h, port));
    };
    // The host with the name "dns" and a port stays what it was.
    const old = (try sock.parsePolicy(a, "allow=dns:53,dns:80-90")).?;
    try t.expect(old.allow[0].lookup == null and sock.hostRule(old, "dns", 53) and sock.hostRule(old, "dns", 85));
    try t.expect(!sock.hostRule(old, "dns", 91) and !sock.lookupRule(old, "53"));
}

test "dns: resolve asks for no name that has no rule" {
    var b: Bed = .{};
    try b.start("loopback");
    defer b.end();
    const refused =
        \\set r {}
        \\foreach n $names {
        \\    lappend r [catch {ztcl::dns resolve $n} m o] [dict get $o -errorcode]
        \\    lappend r [catch {ztcl::dns resolve -command got $n} m o] [dict get $o -errorcode]
        \\}
        \\list [lsort -unique $r] $got
    ;
    _ = try ev(&b.it, "set names {a.example.test A.EXAMPLE.TEST. gone.example.test}");
    try b.expect("{1 {ZTCL NET DENIED}} {}", refused);
    for ([_][]const u8{ "allow=127.0.0.1", "allow=in:0.0.0.0/0", "allow=dns:b.example.test,dns:*.a.example.test,dns:example.test,dns:53" }) |p| {
        try b.net(p);
        try b.expect("{1 {ZTCL NET DENIED}} {}", refused);
    }
    try b.expect("couldn't resolve \"a.example.test\": the network policy does not allow the lookup", "catch {ztcl::dns resolve a.example.test} m; set m");
    try t.expectEqual(@as(u32, 0), b.asked());
    // A host rule with a port, a suffix, each name, and any.
    for ([_][]const u8{ "allow=a.example.test:443", "allow=*.Example.Test", "allow=dns:A.example.test", "allow=dns:*.example.test.", "allow=dns:*", "any" }) |p| {
        try b.net(p);
        try b.expect("192.0.2.10 192.0.2.10", "list [ztcl::dns resolve -type A a.example.test] [ztcl::dns resolve -type A A.EXAMPLE.test.]");
    }
    try t.expectEqual(@as(u32, 12), b.asked());
}

test "dns: resolve checks each candidate of the search list" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const Rules = struct {
        fn ok(ctx: *const anyopaque, name: []const u8) bool {
            return sock.lookupRule(@as(*const sock.Policy, @ptrCast(@alignCast(ctx))).*, name);
        }
    };
    var c: dns.Config = .{};
    dns.parseResolvConf("search corp.test lab.test\n", &c);
    const p = (try sock.parsePolicy(arena.allocator(), "allow=dns:wall.lab.test")).?;
    const got = dns.plan(&c, "wall", .{ .ctx = &p, .ok = Rules.ok });
    try t.expectEqual(@as(usize, 1), got.n);
    try t.expectEqualStrings("wall.lab.test", got.names[0].slice());
    try t.expectEqual(@as(usize, 0), dns.plan(&c, "door", .{ .ctx = &p, .ok = Rules.ok }).n);
}

test "dns: an address of a lookup opens nothing" {
    var b: Bed = .{};
    try b.start("allow=dns:*");
    defer b.end();
    // Local addresses are data too: no connection follows.
    try b.expect("127.0.0.1 169.254.169.254 192.0.2.10", "list [ztcl::dns resolve here.example.test] [ztcl::dns resolve meta.example.test] [ztcl::dns resolve -type A a.example.test]");
    try t.expectEqual(@as(usize, 0), b.it.hosts.dns_cache.entries.items.len);
    const q = b.asked();
    try b.expect("{ZTCL NET DENIED}",
        \\set u [ztcl::socket udp]
        \\set r {}
        \\foreach s {
        \\    {socket here.example.test 80} {socket 127.0.0.1 80} {socket -async here.example.test 80}
        \\    {socket a.example.test 80} {socket 192.0.2.10 80} {socket -async 192.0.2.10 80}
        \\    {socket -server x -myaddr 127.0.0.1 0} {socket -myaddr 127.0.0.1 a.example.test 80}
        \\    {ztcl::socket udp here.example.test 80} {ztcl::socket udp 127.0.0.1 80} {ztcl::socket udp -myaddr 127.0.0.1}
        \\    {fconfigure $u -remote {here.example.test 80}} {fconfigure $u -remote {127.0.0.1 80}}
        \\} {
        \\    if {![catch $s m o]} {error "open: $s"}
        \\    lappend r [dict get $o -errorcode]
        \\}
        \\close $u
        \\lsort -unique $r
    );
    // The lookup of socket for a name of a dns: rule sends no query.
    try t.expectEqual(q, b.asked());
}

test "dns: the results of resolve, with and without -command" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    _ = try ev(&b.it,
        \\proc both {args} {
        \\    set code [catch {ztcl::dns resolve {*}$args} m o]
        \\    set ::got {}
        \\    set r [ztcl::dns resolve -command {got x} {*}$args]
        \\    if {$r ne "" || $::got ne {}} {error "early: $r $::got"}
        \\    vwait ::got
        \\    set want [list x [lindex $args end] [list [lindex {ok error} $code] $m]]
        \\    if {[lindex $::got 0] ne $want} {error "$::got is not $want"}
        \\    if {$code} {list $m [dict get $o -errorcode]} else {set m}
        \\}
    );
    try b.expect("192.0.2.10 2001:db8::10", "both a.example.test");
    try b.expect("192.0.2.10", "both -type A a.example.test");
    try b.expect("2001:db8::10", "both -type AAAA c.example.test");
    try b.expect("10.1.2.3 192.168.0.9", "both mix.example.test");
    try b.expect("192.0.2.20", "both tc.example.test");
    // A type alone does not wait for the answer of the other type.
    const begin = tcl.proc.nowMs();
    try b.expect("192.0.2.40", "both -type A slowv6.example.test");
    try t.expect(tcl.proc.nowMs() - begin < 1000);
    try b.expect("{couldn't resolve \"mix.example.test\": the name has no address of the type} {ZTCL DNS NODATA}", "both -type AAAA mix.example.test");
    try b.expect("{couldn't resolve \"none.example.test\": the name has no address} {ZTCL DNS NODATA}", "both none.example.test");
    try b.expect("{couldn't resolve \"gone.example.test\": the name is unknown} {POSIX ENOENT {host is unknown}}", "both gone.example.test");
    try b.expect("{couldn't resolve \"slow.example.test\": the lookup timed out} {POSIX ETIMEDOUT {connection timed out}}", "both -timeout 150 slow.example.test");
    // An address and localhost need no query, and no rule.
    const q = b.asked();
    for ([_][]const u8{ "any", "loopback", "allow=192.0.2.1" }) |p| {
        try b.net(p);
        try b.expect("192.0.2.7 ::1 {127.0.0.1 ::1} 127.0.0.1", "list [both 192.0.2.7] [both ::1] [both LocalHost.] [both -type A localhost]");
        try b.expect("{couldn't resolve \"192.0.2.7\": the name has no address of the type} {ZTCL DNS NODATA}", "both -type AAAA 192.0.2.7");
    }
    try t.expectEqual(q, b.asked());
}

test "dns: a time out of resolve is the shorter one of -timeout and the embedder" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    b.it.hosts.dns_timeout_ms = 200;
    const begin = tcl.proc.nowMs();
    try b.expect("POSIX ETIMEDOUT {connection timed out}", "catch {ztcl::dns resolve -timeout 60000 slow.example.test} m o; dict get $o -errorcode");
    try t.expect(tcl.proc.nowMs() - begin < 2000);
}

test "dns: bad arguments of resolve are errors at once" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    const usage = "wrong # args: should be \"ztcl::dns resolve ?-type A|AAAA? ?-timeout ms? ?-command prefix? name\"";
    for ([_][2][]const u8{
        .{ "", usage },
        .{ "-type A", usage },
        .{ "a b.test c", "bad option \"a\": must be -command, -timeout, or -type" },
        .{ "-type TXT a.test", "bad type \"TXT\": must be A or AAAA" },
        .{ "-timeout 0 a.test", "bad timeout \"0\": must be 1 or more milliseconds" },
        .{ "-command {} a.test", "bad command prefix: the list is empty" },
        .{ "{a b.test}", "couldn't resolve \"a b.test\": a name has letters, digits, hyphens, underscores, and dots" },
        .{ "-command got a..b", "couldn't resolve \"a..b\": a name has letters, digits, hyphens, underscores, and dots" },
        .{ "{}", "couldn't resolve \"\": a name has letters, digits, hyphens, underscores, and dots" },
    }) |k| {
        const script = try std.fmt.allocPrint(b.it.alloc(), "catch {{ztcl::dns resolve {s}}} m; set m", .{k[0]});
        try b.expect(k[1], script);
    }
    try b.expect("", "update; set ::got");
    try t.expectEqual(@as(u32, 0), b.asked());
}

test "dns: resolve reads the hosts file only for a name with a rule" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    const path = if (builtin.os.tag == .windows) return error.SkipZigTest else "/etc/hosts";
    const text = std.Io.Dir.cwd().readFileAlloc(t.io, path, t.allocator, .limited(1 << 20)) catch return error.SkipZigTest;
    defer t.allocator.free(text);
    // The first name of the file that is not localhost.
    var lines = std.mem.splitScalar(u8, text, '\n');
    const name = find: while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
        if (sys.parseAddr(words.next() orelse continue) == null) continue;
        while (words.next()) |w| if (dns.validName(w) and !std.ascii.eqlIgnoreCase(w, "localhost")) break :find w;
    } else return error.SkipZigTest;
    const a = b.it.alloc();
    var want: std.ArrayList(sys.Addr) = .empty;
    try sys.hostsMatch(a, text, name, &want);
    const first = try sock.addrText(&b.it, want.items[0]);
    try b.net(try std.fmt.allocPrint(a, "allow=dns:{s}", .{name}));
    try b.expect(first, try std.fmt.allocPrint(a, "lindex [ztcl::dns resolve {s}] 0", .{name}));
    try b.net("allow=dns:other.example.test");
    try b.expect("ZTCL NET DENIED", try std.fmt.allocPrint(a, "catch {{ztcl::dns resolve {s}}} m o; dict get $o -errorcode", .{name}));
    try t.expectEqual(@as(u32, 0), b.asked());
}

test "dns: resolve waits in the event loop, and a coroutine yields" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    // Other events run during the wait.
    try b.expect("1 1", "set tick 0; after 20 {set tick 1}; list [catch {ztcl::dns resolve -timeout 200 slow.example.test}] $tick");
    if (!tcl.coro.supported) return;
    try b.expect("back 192.0.2.10 {1 {couldn't resolve \"gone.example.test\": the name is unknown}}",
        \\set log {}
        \\proc work {} {
        \\    lappend ::log [ztcl::dns resolve -type A a.example.test]
        \\    lappend ::log [list [catch {ztcl::dns resolve gone.example.test} m] $m]
        \\    set ::end 1
        \\}
        \\coroutine co work
        \\lappend log back
        \\vwait end
        \\set log
    );
    // An early resume of the coroutine does not end its wait.
    try b.expect("{} 192.0.2.10", "set r {}; coroutine co2 apply {{} {set ::r [ztcl::dns resolve -type A a.example.test]}}; co2; co2; set x $r; vwait r; list $x $r");
    // A coroutine that ends during its query drops its entry, and a new
    // one with its name gets no resume.
    try b.expect("0 0",
        \\coroutine co3 apply {{} {ztcl::dns resolve -timeout 100 slow.example.test}}
        \\rename co3 {}
        \\set woke 0
        \\coroutine co3 apply {{} {yield; set ::woke 1}}
        \\after 300 {set end 2}
        \\vwait end
        \\list $woke [array size ::ztcl::dns::got]
    );
    // The compare command of lsort cannot yield, so its wait is a vwait.
    try b.expect("a b", "set r {}; coroutine co4 apply {{} {set ::r [lsort -command {apply {{x y} {ztcl::dns resolve -type A a.example.test; string compare $x $y}}} {b a}]}}; if {$r eq {}} {vwait r}; set r");
}

test "dns: resolve with no event loop blocks in the call" {
    if (!on) return error.SkipZigTest;
    var s: kit.Server = .{ .fd = undefined, .addr = undefined };
    try s.start();
    defer s.end();
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket));
    it.hosts.net = .any;
    it.hosts.dns_servers = &.{s.addr};
    try t.expectEqualStrings("192.0.2.10 2001:db8::10", try ev(&it, "package require ztcl::dns; ztcl::dns resolve a.example.test"));
    try t.expectEqualStrings("POSIX ENOENT {host is unknown}", try ev(&it, "catch {ztcl::dns resolve gone.example.test} m o; dict get $o -errorcode"));
    try t.expectEqualStrings("-command needs the event loop", try ev(&it, "catch {ztcl::dns resolve -command x a.example.test} m; set m"));
    try t.expectEqualStrings("127.0.0.1", try ev(&it, "ztcl::dns resolve -type A localhost"));
}

test "dns: an interpreter that ends during a query of resolve gets no call" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    // A child that goes away during its query.
    try b.expect("{}",
        \\interp create kid
        \\kid alias tell got
        \\kid eval {
        \\    package require ztcl::dns
        \\    ztcl::dns resolve -timeout 100 -command tell slow.example.test
        \\    ztcl::dns resolve -command tell a.example.test
        \\    ztcl::dns resolve -command tell 192.0.2.1
        \\}
        \\interp delete kid
        \\after 300 {set end 1}
        \\vwait end
        \\list $got
    );
    // A script that deletes its own interpreter.
    try b.expect("bye", "interp create kid; kid alias die apply {{args} {interp delete kid; set ::end bye}}; kid eval {package require ztcl::dns; ztcl::dns resolve -command die a.example.test; ztcl::dns resolve -command die a.example.test}; vwait end; update; set end");
    // An error of a script is a background error.
    try b.expect("oops", "proc bg {m o} {set ::end $m}; interp bgerror {} bg; ztcl::dns resolve -command {apply {args {error oops}}} 192.0.2.1; vwait end; set end");
    // The channel of a lookup is not a name of the script.
    try b.expect("1", "set n [llength [chan names]]; ztcl::dns resolve -command got slow.example.test; expr {[llength [chan names]] == $n}");
    // The interpreter of the bed ends with that query still open.
}

test "dns: an interpreter has at most 64 lookups of resolve that wait" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    try t.expectEqual(64, @import("dnscmd.zig").max_waiting);
    const full = "{couldn't resolve \"192.0.2.1\": an interpreter has at most 64 lookups that wait} {ZTCL LIMIT LOOKUPS} 0";
    _ = try ev(&b.it,
        \\proc fill {i} {
        \\    interp eval $i {
        \\        set k 0
        \\        while {![catch {ztcl::dns resolve -command done 192.0.2.1} m o]} {incr k}
        \\        list $k $m [dict get $o -errorcode]
        \\    }
        \\}
        \\proc make {} {
        \\    interp create kid
        \\    kid eval {package require ztcl::dns; set calls 0; proc done args {incr ::calls}}
        \\}
        \\set calls 0
        \\proc done args {incr ::calls}
    );
    // The error comes at once, and no script ran yet.
    try b.expect("64 " ++ full, "list {*}[fill {}] $calls");
    // A child has its own places, and they go with it.
    try b.expect("64 64 64", "set r {}; foreach x {1 2 3} {make; lappend r [lindex [fill kid] 0]; interp delete kid}; set r");
    // A lookup that ended frees its place before its script runs.
    try b.expect("{} 1", "set r {}; proc done args {incr ::calls; if {$::calls == 1} {set ::r [ztcl::dns resolve -command done 192.0.2.1]}}; vwait calls; list $r $calls");
    try b.expect("65", "while {$calls < 65} {vwait calls}; set calls");
    try b.expect("64", "lindex [fill {}] 0");
    // The script of a full child deletes the child: a new one is free.
    try b.expect("64 64", "make; kid alias done apply {{args} {interp delete kid; set ::gone 1}}; set r [lindex [fill kid] 0]; vwait gone; update; make; lappend r [lindex [fill kid] 0]");
}

test "dns: past the limit of the threads, -command still gets its result from the event loop" {
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    const n = tcl.dnsjob.max_owner + 2;
    const script = try std.fmt.allocPrint(b.it.alloc(), "for {{set i 0}} {{$i < {d}}} {{incr i}} {{ztcl::dns resolve -timeout 400 -command [list got $i] slow.example.test}}; set r [llength $got]; while {{[llength $got] < {d}}} {{vwait got}}; list $r [llength [lsort -unique $got]]", .{ n, n });
    try b.expect(try std.fmt.allocPrint(b.it.alloc(), "0 {d}", .{n}), script);
}

test "dns: a child whose lookups time out does not hold the lookups of the others (#2600)" {
    if (!on or !tcl.dnsjob.supported) return error.SkipZigTest;
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    const meter = @import("meter.zig");
    // The child and its own child ask for 40 names with no answer. Then the
    // main interpreter and a second child ask for a name with an answer.
    _ = try ev(&b.it,
        \\interp create kid
        \\kid eval {
        \\    package require ztcl::dns
        \\    interp create kid
        \\    set script {package require ztcl::dns; proc done args {incr ::calls}; set calls 0; for {set i 0} {$i < 20} {incr i} {ztcl::dns resolve -timeout 1500 -command done slow.example.test}}
        \\    eval $script
        \\    kid eval $script
        \\}
        \\interp create other
        \\other eval {package require ztcl::dns; proc done args {set ::r $args}}
    );
    const begin = meter.monoNs();
    try b.expect("ok 127.0.0.1", "ztcl::dns resolve -command got here.example.test; vwait got; lindex $got end end");
    try b.expect("127.0.0.1", "other eval {ztcl::dns resolve -command done here.example.test; vwait r; lindex $r end end}");
    try t.expect(meter.monoNs() - begin < 1000 * std.time.ns_per_ms);
    // The lookups that wait run too, 8 at a time, and none is lost.
    try b.expect("20 20", "kid eval {while {$calls < 20 || [kid eval {set calls}] < 20} {after 20 {set tick 1}; vwait tick}; list $calls [kid eval {set calls}]}");
    try t.expect(meter.monoNs() - begin > 7000 * std.time.ns_per_ms);
}

test "dns: a lookup that waits goes away with its interpreter (#2600)" {
    if (!on or !tcl.dnsjob.supported) return error.SkipZigTest;
    var b: Bed = .{};
    try b.start("any");
    defer b.end();
    const meter = @import("meter.zig");
    const begin = meter.monoNs();
    try b.expect("ok 127.0.0.1",
        \\for {set i 0} {$i < 60} {incr i} {set c [socket -async slow.example.test 80]; if {$i >= 8} {close $c} else {lappend keep $c}}
        \\ztcl::dns resolve -command got here.example.test
        \\vwait got
        \\foreach c $keep {close $c}
        \\lindex $got end end
    );
    // It waits for one time out of the 8 that run, and for none of the 52
    // that closed.
    const took = meter.monoNs() - begin;
    try t.expect(took < 2 * @as(u64, b.it.hosts.dns_timeout_ms) * std.time.ns_per_ms);
}
