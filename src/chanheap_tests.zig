//! Tests of `interp share` and `interp transfer` between two heaps, for
//! each kind of channel with more state than its buffers (ztcl#2569):
//! TLS, UDP, PTY, `chan create`, `chan push`, `zlib push`, and a server
//! socket. A test runs its scripts one by one. After each one it writes
//! new values over the free memory of both heaps and collects them, so a
//! word that only the record of the other heap reaches fails the test.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;
const Cap = tcl.interp.Capability;

const host = struct {
    fn now(_: ?*anyopaque) i64 {
        return std.Io.Clock.awake.now(t.io).toMicroseconds();
    }
    fn sleep(_: ?*anyopaque, us: i64) void {
        t.io.sleep(.fromMicroseconds(us), .awake) catch {};
    }
};

const Bench = struct {
    it: tcl.Interp,
    tmp: t.TmpDir,

    fn init(b: *Bench) !void {
        b.tmp = t.tmpDir(.{});
        errdefer b.tmp.cleanup();
        const it = &b.it;
        try it.init(t.allocator);
        errdefer it.deinit();
        var buf: [256]u8 = undefined;
        try tcl.fsroot.setRoot(it, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{b.tmp.sub_path}));
        var caps = @backingInt(Cap.interp) | @backingInt(Cap.file) | @backingInt(Cap.channels) | @backingInt(Cap.event) | @backingInt(Cap.socket) | @backingInt(Cap.package);
        caps |= @backingInt(Cap.exec);
        try it.allow(caps);
        it.child_own_heap = true;
        it.hosts.exec = .{ .allow = &.{"sh"}, .timeout_ms = 0, .env = &.{"PATH=/usr/bin:/bin"} };
        it.hosts.event = .{ .now = host.now, .sleep = host.sleep };
        _ = try it.eval(
            \\proc junk {} {set l {}; for {set i 0} {$i < 400} {incr i} {lappend l [string repeat z [expr {$i % 90 + 1}]] [list $i $i]}; return}
            \\proc wait {{n 30}} {after $n {set ::z 1}; vwait ::z}
            \\proc T s {if {[catch {uplevel #0 $s} m]} {return E$m}; return ok$m}
            \\set out {}
        );
    }

    fn deinit(b: *Bench) void {
        b.it.deinit();
        b.tmp.cleanup();
    }

    /// Runs each script, and gives the variable `out`.
    fn run(b: *Bench, scripts: []const []const u8) ![]const u8 {
        for (scripts) |s| {
            _ = b.it.eval(s) catch |e| {
                std.debug.print("{s}: {s}\n", .{ s, b.it.str(b.it.result) catch "" });
                return e;
            };
            _ = try b.it.eval("junk; foreach c [interp children] {$c eval [list proc junk {} [info body junk]]; $c eval junk}");
            b.it.collect();
            var kids = b.it.children.valueIterator();
            while (kids.next()) |k| k.*.it.collect();
        }
        return b.it.str(try b.it.eval("set r $::out; set ::out {}; set r"));
    }
};

const handlers =
    \\interp create c
    \\c eval {
    \\  set n 0; set log {}
    \\  proc H {p cmd id args} {global n log; lappend log $cmd; switch $cmd {
    \\    initialize {return {initialize finalize watch read write cget cgetall seek}}
    \\    read {incr n; return "$p$n-a\n$p$n-b\n"}
    \\    write {lappend log [lindex $args 0]; string length [lindex $args 0]}
    \\    cget {return v}
    \\    cgetall {return {-x v}}
    \\    seek {return 7}
    \\  }}
    \\  proc X {cmd id args} {switch $cmd {
    \\    initialize {return {initialize finalize read write flush drain clear}}
    \\    read {string toupper [lindex $args 0]}
    \\    write {return <[lindex $args 0]>}
    \\  }}
    \\}
;

test "a channel of chan create in two heaps: its maker runs the handler (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    try t.expectEqualStrings("k1-a k1-b k2-a k2-b v 7", try b.run(&.{
        handlers,
        "set f [c eval {chan create {read write} [list H [string repeat k 1]]}]; lappend out [c eval \"gets $f\"]",
        "interp share c $f {}; lappend out [gets $f]",
        "lappend out [c eval \"gets $f\"]",
        "lappend out [gets $f] [fconfigure $f -x] [seek $f 0; tell $f]",
    }));
    // An event that the maker posts runs the script of the parent. The
    // maker lets its hold go, and runs `finalize` at the last close. The
    // write goes back over the line that waits, so `seek` comes first, as
    // in tclsh 8.6.14.
    try t.expectEqualStrings("k3-a ok {seek write {hey\n}} 1", try b.run(&.{
        "fileevent $f readable {lappend out [gets $f]; fileevent $f readable {}}; c eval \"chan postevent $f read\"; wait",
        "c eval {set log {}}; puts $f hey; flush $f; lappend out [T {c eval \"close $f\"}] [c eval {set log}]",
        "close $f; lappend out [string match *finalize [c eval {set log}]]",
    }));
    // The delete of the maker.
    try t.expectEqualStrings("k4-a okk4-b {EOwner lost} {EOwner lost}", try b.run(&.{
        "set f [c eval {chan create {read write} {H k}}]; interp share c $f {}; lappend out [gets $f]; interp delete c",
        "lappend out [T {gets $f}] [T {gets $f}] [T {close $f}]",
    }));
}

test "a transform of chan push in two heaps (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    // Each interp has a layer on one channel, and each pops one.
    try t.expectEqualStrings("<[a]><[b]><c>d", try b.run(&.{
        handlers,
        "proc Y {cmd id args} {switch $cmd {initialize {return {initialize finalize read write}} read {string map {A x} [lindex $args 0]} write {return \\[[lindex $args 0]\\]}}}",
        "set f [open f w]; interp share {} $f c; c eval \"chan push $f X\"",
        "chan push $f Y; puts -nonewline $f a; flush $f",
        "c eval \"puts -nonewline $f b; flush $f\"",
        "chan pop $f; puts -nonewline $f c; flush $f",
        "c eval \"chan pop $f; puts -nonewline $f d; close $f\"; close $f",
        "set f [open f]; set out [read $f]; close $f",
    }));
    // The delete of the interp of the lower layer.
    try t.expectEqualStrings("xBC {EOwner lost}", try b.run(&.{
        "set f [open f w]; puts $f abc\\n[string repeat d 5000]; close $f",
        "set f [open f]; fconfigure $f -buffersize 10; interp transfer {} $f c; c eval \"chan push $f X\"",
        "interp transfer c $f {}; chan push $f Y; lappend out [gets $f]; interp delete c",
        "lappend out [T {read $f}]; catch {close $f}",
    }));
}

test "zlib push goes on in another heap, and past the interp that pushed it (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    try t.expectEqualStrings("one two three four 1 5000", try b.run(&.{
        "interp create c; set f [open f wb]; interp share {} $f c; c eval \"zlib push gzip $f -header {filename n}; puts $f one\"",
        "puts $f two",
        "c eval \"puts $f three; close $f\"; interp delete c",
        "puts $f four; puts -nonewline $f [string repeat q 5000]; close $f",
        "interp create c; set f [open f rb]; zlib push gunzip $f; lappend out [gets $f]; interp transfer {} $f c",
        "lappend out [c eval \"gets $f\"]; interp transfer c $f {}",
        "lappend out [gets $f] [gets $f] [string match *filename* [fconfigure $f -header]] [string length [read $f]]; close $f",
    }));
}

test "a UDP channel in two heaps keeps its remote address (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    for ([_][]const u8{ "share", "transfer" }) |op| {
        var buf: [64]u8 = undefined;
        try t.expectEqualStrings("one two back 1", try b.run(&.{
            try std.fmt.bufPrint(&buf, "set op {s}; interp create c", .{op}),
            "set peer [ztcl::socket udp -myaddr 127.0.0.1]; set pp [lindex [fconfigure $peer -sockname] 2]; interp create d",
            "c eval {for {set i 0} {$i < 40} {incr i} {close [ztcl::socket udp -myaddr 127.0.0.1]}}; set f [c eval {ztcl::socket udp -myaddr 127.0.0.1}]",
            "c eval \"fconfigure $f -buffering none -translation binary -remote {127.0.0.1 $pp}; puts -nonewline $f one\"; lappend out [read $peer 3]",
            "interp $op c $f {}; puts -nonewline $f two; lappend out [read $peer 3]",
            "interp $op {} $f d; set port [lindex [d eval \"fconfigure $f -sockname\"] 2]; interp delete c",
            "fconfigure $peer -buffering none -remote [list 127.0.0.1 $port]; puts -nonewline $peer back; lappend out [d eval \"read $f 4\"]",
            "lappend out [expr {[d eval \"fconfigure $f -remote\"] eq [list 127.0.0.1 $pp]}]; d eval \"close $f\"; catch {close $f}; close $peer; interp delete d",
        }));
    }
}

test "a PTY goes to another heap with its program (#2569)" {
    if (comptime !tcl.interp.chan_supported or !tcl.interp.exec_supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    if (comptime !@import("pty.zig").supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    try t.expectEqualStrings("hi yo {got yo} ok", try b.run(&.{
        "interp create c; set f [lindex [c eval {ztcl::pty spawn sh -c {echo hi; read x; echo got $x}}] 0]; lappend out [string trim [c eval \"gets $f\"]]",
        "interp transfer c $f {}; interp delete c; interp create d; interp share {} $f d; puts $f yo; flush $f",
        "lappend out [string trim [d eval \"gets $f\"]]; interp delete d",
        "lappend out [string trim [gets $f]] [T {close $f}]",
    }));
}

test "the maker of a server socket accepts for a holder in another heap (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const made = "interp create c; c eval {set who child}; set s [c eval {socket -server {apply {{s a p} {puts $s $::who; close $s}}} -myaddr 127.0.0.1 0}]; set port [lindex [c eval \"fconfigure $s -sockname\"] 2]";
    const hit = "set k [socket 127.0.0.1 $port]; fconfigure $k -blocking 0; fileevent $k readable {set ::z 2}; set id [after 5000 {set ::z 3}]; vwait z; after cancel $id; lappend out [gets $k]; close $k";
    try t.expectEqualStrings("child child child 1", try b.run(&.{
        made,
        "interp transfer c $s {}",
        hit,
        "interp transfer {} $s c",
        hit,
        "interp share c $s {}; c eval \"close $s\"",
        hit,
        "close $s; lappend out [catch {socket 127.0.0.1 $port}]; interp delete c",
    }));
    try t.expectEqualStrings("ok 1", try b.run(&.{
        made,
        "interp transfer c $s {}; interp delete c",
        "lappend out [T {close $s}] [catch {socket 127.0.0.1 $port}]",
    }));
}

test "a background fcopy goes on after interp share and transfer (#2569)" {
    if (comptime !tcl.interp.chan_supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    for ([_]bool{ true, false }) |own| {
        b.it.child_own_heap = own;
        for ([_][]const u8{ "share", "transfer" }) |op| {
            for ([_][]const u8{ "$r", "$w2" }) |end| {
                var buf: [96]u8 = undefined;
                try t.expectEqualStrings("{one two} 8 ok E", try b.run(&.{
                    "interp create c; lassign [chan pipe] r w; lassign [chan pipe] r2 w2; fconfigure $w -buffering none; fconfigure $r -blocking 0; fconfigure $r2 -blocking 0",
                    "set done {}; fcopy $r $w2 -command {lappend done}; puts $w one; wait",
                    try std.fmt.bufPrint(&buf, "set f {s}; interp {s} {{}} $f c", .{ end, op }),
                    "puts $w two; wait; close $w; wait",
                    "lappend out [string map {\\n { }} [string trim [read $r2]]] [lindex $done 0] [T {c eval \"close $f\"}] [string index [T {c eval \"close $f\"}] 0]",
                    "foreach x {r r2 w2} {catch {close [set $x]}}; interp delete c",
                }));
            }
        }
    }
    // A close in the other interp ends the copy with no callback.
    try t.expectEqualStrings("ok 0", try b.run(&.{
        "interp create c; lassign [chan pipe] r w; lassign [chan pipe] r2 w2; fconfigure $w -buffering none; fconfigure $r -blocking 0",
        "set done {}; fcopy $r $w2 -command {lappend done}; interp transfer {} $r c; wait",
        "lappend out [T {c eval \"close $r\"}]; wait; lappend out [llength $done]; foreach x {w r2 w2} {close [set $x]}",
    }));
}

test "each interp of two heaps gets an event of a channel one time (#2569)" {
    if (comptime !tcl.interp.chan_supported) return;
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    // `p` has the heap of the main interp, and `c` its own heap.
    b.it.child_own_heap = false;
    _ = try b.it.eval("interp create p");
    b.it.child_own_heap = true;
    try t.expectEqualStrings("{1 1 1} {2 - 2} {3 - -}", try b.run(&.{
        \\interp create c
        \\proc h {cmd ch args} {switch $cmd {initialize {return {initialize finalize watch read}} read {return x}}}
        \\set r [chan create r h]; interp share {} $r p; interp share {} $r c
        \\proc counts {} {lmap i {{} p c} {expr {$i ne {} && ![interp exists $i] ? "-" : [interp eval $i {set ::n}]}}}
        ,
        "foreach i {{} p c} {interp eval $i {set ::n 0}; interp eval $i [list fileevent $r readable {incr ::n}]}",
        "chan postevent $r read; wait; lappend out [counts]",
        "interp delete p",
        "chan postevent $r read; wait; lappend out [counts]",
        "interp delete c",
        "chan postevent $r read; wait; lappend out [counts]; close $r",
    }));
}
