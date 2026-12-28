//! Tests of the follow-ups of #73 and #2222: a foreground `fcopy` from a
//! nonblocking input, a `source` of the main script from a proc, and a
//! child interp made under a compute limit that runs out, and a read of
//! a `zlib push` on a nonblocking channel with no data yet, and the
//! names of `zipfs mkzip` of the folder `.`, and the order of the events
//! of one pass of the loop.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;
const t = std.testing;
const ev = @import("testkit.zig").eval;

test "a foreground fcopy from a nonblocking input copies all and keeps its mode (#73)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels));
    try t.expectEqualStrings("7 0 {abc\ndef}", try ev(&it,
        \\lassign [chan pipe] r w
        \\lassign [chan pipe] r2 w2
        \\fconfigure $r -blocking 0
        \\puts -nonewline $w "abc\ndef"
        \\close $w
        \\set n [fcopy $r $w2]
        \\close $w2
        \\set got [read $r2]
        \\set mode [fconfigure $r -blocking]
        \\close $r; close $r2
        \\list $n $mode $got
    ));
}

test "a source of the main script from a proc passes break on (#2222)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "main.tcl", .data = "break\n" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("0 1", try ev(&it,
        \\set ::tcl::tclshSource /main.tcl
        \\proc p {} {set n 0; foreach i {1 2 3} {incr n; source /main.tcl}; return $n}
        \\list [catch {p} m] $m
    ));
    try t.expectEqualStrings("1 {invoked \"break\" outside of a loop}", try ev(&it, "list [catch {source /main.tcl} m] $m"));
}

test "a child made as the compute limit runs out frees its memory (#2222)" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.interp));
    var n: u64 = 1;
    while (n < 4000) : (n *= 2) {
        it.compute_limit = n;
        // An error is expected here: eval with no print, so that the run
        // of the tests writes nothing to stderr.
        _ = it.eval("interp create") catch {};
    }
}

test "a nested source of the main file passes a break on (#2222)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "main.tcl", .data = "break\n" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("1 {invoked \"break\" outside of a loop}", try ev(&it,
        \\set ::tcl::tclshSource /main.tcl
        \\list [catch {source /main.tcl} m] $m
    ));
    // The main source took the name away: the next one passes it on.
    try t.expectEqualStrings("3", try ev(&it, "catch {source /main.tcl}"));
}

test "file owned is 0 for the root folder of the sandbox, a design choice (#2222)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "f.txt", .data = "x" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    // The root is no file of the script: a script owns only what is in it.
    try t.expectEqualStrings("0 1", try ev(&it, "list [file owned /] [file owned /f.txt]"));
}

test "zlib push on a nonblocking channel with no data yet reads nothing and is not at the end (ztcl#2383)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels));
    try t.expectEqualStrings("{} 0 8000 1", try ev(&it,
        \\lassign [chan pipe] r w
        \\fconfigure $r -translation binary -blocking 0
        \\fconfigure $w -translation binary
        \\zlib push gunzip $r
        \\set first [read $r]
        \\set eof [eof $r]
        \\puts -nonewline $w [zlib gzip [string repeat a 8000]]
        \\close $w
        \\set got {}
        \\while {![eof $r]} {append got [read $r]}
        \\close $r
        \\list $first $eof [string length $got] [expr {$got eq [string repeat a 8000]}]
    ));
}

test "zipfs mkzip of the folder . gives names with no ./ at their start (ztcl#2383)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "enc");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "enc/cp850.enc", .data = "x\n" });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("//zipfs:/abc/cp850.enc //zipfs:/def/cp850.enc", try ev(&it,
        \\cd /enc
        \\zipfs mkzip /t.zip .
        \\zipfs mount /t.zip abc
        \\set f [open /t.zip rb]; set d [read $f]; close $f
        \\zipfs mountdata $d def
        \\list {*}[zipfs list -glob //zipfs:/abc/cp*] {*}[zipfs list -glob //zipfs:/def/cp*]
    ));
}

test "the handler of a channel that was added last runs first (#2615)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event));
    @import("testkit.zig").clock = 0;
    @import("testkit.zig").fakeEvents(&it);
    _ = try ev(&it,
        \\proc drv {cmd ch args} {
        \\    switch $cmd {
        \\        initialize {return {initialize finalize watch read write}}
        \\        read {return -code error EAGAIN}
        \\        write {return 1}
        \\    }
        \\}
        \\proc order {body} {
        \\    set ::log {}
        \\    set ::ch [chan create {read write} drv]
        \\    uplevel #0 $body
        \\    chan postevent $::ch {read write}
        \\    after 5 {set d 1}
        \\    vwait ::d
        \\    close $::ch
        \\    return $::log
        \\}
    );
    // Each answer is the one of tclsh 8.6 and 9.1.
    for ([_][2][]const u8{
        .{ "fileevent $ch readable {lappend log r}; fileevent $ch writable {lappend log w}", "w r" },
        .{ "fileevent $ch writable {lappend log w}; fileevent $ch readable {lappend log r}", "r w" },
        // A new text keeps the place of the script.
        .{ "fileevent $ch readable {lappend log r}; fileevent $ch writable {lappend log w}; fileevent $ch readable {lappend log n}", "w n" },
        // A script that was removed is new again.
        .{ "fileevent $ch readable {lappend log r}; fileevent $ch writable {lappend log w}; fileevent $ch readable {}; fileevent $ch readable {lappend log n}", "n w" },
        // The first script removes the other one, or closes the channel.
        .{ "fileevent $ch readable {lappend log r}; fileevent $ch writable {lappend log w; fileevent $ch readable {}}", "w" },
        .{ "fileevent $ch readable {lappend log r}; fileevent $ch writable {lappend log w; close $ch; set ch [chan create read drv]}", "w" },
    }) |c| {
        const script = try std.fmt.allocPrint(t.allocator, "order {{{s}}}", .{c[0]});
        defer t.allocator.free(script);
        try t.expectEqualStrings(c[1], try ev(&it, script));
    }
}

test "the ready channels of a pass run before its due timers (#2615)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event));
    @import("testkit.zig").clock = 0;
    @import("testkit.zig").fakeEvents(&it);
    try t.expectEqualStrings("a T2 T1", try ev(&it,
        \\lassign [chan pipe] r w
        \\puts $w x
        \\flush $w
        \\fconfigure $r -blocking 0
        \\fileevent $r readable {lappend log a; gets $r}
        \\after 5 {lappend log T1; set d 1}
        \\after 3 {lappend log T2}
        \\after 15
        \\vwait d
        \\close $r; close $w
        \\set log
    ));
}

// Each expected value of the three tests below is of tclsh 8.6.14.

test "seek, tell, and truncate on a channel with zlib push fail, and no data is lost (ztcl#2641)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    _ = try ev(&it,
        \\proc seeks c {
        \\    foreach where {start current end} {
        \\        lappend out [catch {seek $c 0 $where} m o] [string map [list $c F] $m] [dict get $o -errorcode]
        \\    }
        \\    return [lsort -unique $out]
        \\}
    );
    // A channel that writes: the bytes before the push stay too.
    try t.expectEqualStrings("4 -1 {1 {POSIX EINVAL {invalid argument}} {error during seek on \"F\": invalid argument}} 1 {could not determine current location in \"F\": invalid argument}", try ev(&it,
        \\set c [open z.gz wb]
        \\puts -nonewline $c HEAD
        \\set out [tell $c]
        \\zlib push gzip $c
        \\puts -nonewline $c [string repeat 0123456789 50]
        \\lappend out [tell $c] [seeks $c] [catch {chan truncate $c} m] [string map [list $c F] $m]
        \\close $c
        \\set out
    ));
    // A channel that reads goes on where it was, and has its position
    // again after `chan pop`.
    try t.expectEqualStrings("HEAD -1 01234 -1 {1 {POSIX EINVAL {invalid argument}} {error during seek on \"F\": invalid argument}} 56789 490 1 -1 1 0 HEAD", try ev(&it,
        \\set c [open z.gz rb]
        \\set out [read $c 4]
        \\zlib push gunzip $c
        \\lappend out [tell $c] [read $c 5] [tell $c] [seeks $c] [read $c 5]
        \\lappend out [string length [read $c]] [catch {seek $c 0}] [tell $c]
        \\chan pop $c
        \\lappend out [expr {[tell $c] == [file size z.gz]}] [catch {seek $c 0}] [read $c 4]
        \\close $c
        \\set out
    ));
}

test "seek and tell on a channel with a chan push that gives each byte still work (ztcl#2641)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try t.expectEqualStrings("6 0 2 cd", try ev(&it,
        \\namespace eval same {
        \\    proc initialize {c m} {return {initialize finalize read write}}
        \\    proc read {c b} {return $b}
        \\    proc write {c b} {return $b}
        \\    proc finalize c {}
        \\    namespace export *
        \\    namespace ensemble create
        \\}
        \\set c [open same.tmp wb+]
        \\chan push $c same
        \\puts -nonewline $c abcdef
        \\set out [list [tell $c] [catch {seek $c 2}] [tell $c] [read $c 2]]
        \\close $c
        \\set out
    ));
}

test "one connection of a server socket is one event of the loop (ztcl#2635, ztcl#2645)" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    const testkit = @import("testkit.zig");
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // Three clients wait, and each `vwait` takes one.
    try t.expectEqualStrings("1 2 3", try ev(&it,
        \\proc accept {s a p} {incr ::n; close $s}
        \\set n 0
        \\set l [socket -server accept -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $l -sockname] 2]
        \\foreach i {1 2 3} {lappend clients [socket 127.0.0.1 $port]}
        \\set late [after 5000 {set ::n late}]
        \\foreach i {1 2 3} {vwait n; lappend out $n}
        \\after cancel $late
        \\foreach c [linsert $clients 0 $l] {close $c}
        \\set out
    ));
    // The script of each connection makes the next one, so one always
    // waits. A timer of the first script runs before the 200th.
    try t.expectEqualStrings("timer", try ev(&it,
        \\proc accept {s a p} {
        \\    close $s
        \\    if {[incr ::n] == 1} {after 0 {set ::late timer}}
        \\    if {$::n < 200} next else {set ::late full}
        \\}
        \\proc next {} {
        \\    catch {close $::c}
        \\    set ::c [socket 127.0.0.1 $::port]
        \\}
        \\set n 0
        \\set l [socket -server accept -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $l -sockname] 2]
        \\next
        \\vwait late
        \\close $c
        \\close $l
        \\set late
    ));
}

test "a write after a read goes to the place of the reader on a channel of chan create that can seek" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels));
    _ = try ev(&it,
        \\namespace eval mem {
        \\    proc initialize {ch mode} { expr {$::seek ? {initialize finalize watch read write seek} : {initialize finalize watch read write}} }
        \\    proc finalize ch {}
        \\    proc watch {ch events} {}
        \\    proc read {ch n} {
        \\        set r [string range $::d $::p [expr {$::p + $n - 1}]]
        \\        incr ::p [string length $r]
        \\        return $r
        \\    }
        \\    proc write {ch b} {
        \\        set n [string length $b]
        \\        set ::d [string range $::d 0 [expr {$::p - 1}]]$b[string range $::d [expr {$::p + $n}] end]
        \\        incr ::p $n
        \\        return $n
        \\    }
        \\    proc seek {ch off base} {
        \\        if {$::seek == 2 && $base eq "current" && $off} {error "no way back"}
        \\        set ::p [expr {$off + [dict get [list start 0 current $::p end [string length $::d]] $base]}]
        \\    }
        \\    namespace export *
        \\    namespace ensemble create
        \\}
        \\namespace eval same {
        \\    proc initialize {ch mode} { return {initialize finalize read write} }
        \\    proc finalize ch {}
        \\    proc read {ch b} { return $b }
        \\    proc write {ch b} { return $b }
        \\    namespace export *
        \\    namespace ensemble create
        \\}
        \\proc go {how args} {
        \\    set ::d abc\ndefghijklmnop
        \\    set ::p 0
        \\    set ::seek $how
        \\    set c [chan create {read write} mem]
        \\    fconfigure $c -translation lf -buffersize 8
        \\    set out {}
        \\    foreach step $args { lappend out [string map [list \n / $c C] [eval [string map [list C $c] $step]]] }
        \\    close $c
        \\    lappend out [string map {\n /} $::d]
        \\}
    );
    // Each expected value is of tclsh 8.6.14. The handler of the
    // last case has no `seek`: its reads and its writes are two ways.
    for ([_][2][]const u8{
        .{ "1 {read C 1} {puts -nonewline C XY} {tell C} {read C 2} {tell C}", "a {} 3 /d 5 aXY/defghijklmnop" },
        .{ "1 {gets C} {puts -nonewline C XY} {gets C}", "abc {} fghijklmnop abc/XYfghijklmnop" },
        .{ "1 {gets C} {puts -nonewline C X} {read C 1} {puts -nonewline C Y} {read C 1} {tell C}", "abc {} e {} g 8 abc/XeYghijklmnop" },
        .{ "1 {read C} {puts -nonewline C XY} {read C}", "abc/defghijklmnop {} {} abc/defghijklmnopXY" },
        .{ "1 {read C 1} {puts -nonewline C {}} {read C 1}", "a {} b abc/defghijklmnop" },
        .{ "1 {chan push C same} {read C 1} {puts -nonewline C XY} {read C 2}", "C a {} /d aXY/defghijklmnop" },
        .{ "0 {read C 1} {puts -nonewline C XY} {read C 2}", "a {} bc abc/defgXYjklmnop" },
    }) |c| {
        const script = try std.fmt.allocPrint(t.allocator, "go {s}", .{c[0]});
        defer t.allocator.free(script);
        try t.expectEqualStrings(c[1], try ev(&it, script));
    }
}

test "a half close with -blocking 0 sends the output that waits, and then the peer reads the end" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    @import("testkit.zig").trueEvents(&it);
    // The reader starts late, so most of the 6,000,000 bytes wait in the
    // buffer of the writer at the half close. The loopback of Windows takes
    // all of them at once, so nothing waits there, and only the end counts.
    const out = try ev(&it,
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    after 300 [list fileevent $s readable [list take $s]]
        \\}
        \\proc take s {
        \\    incr ::got [string length [read $s]]
        \\    if {[eof $s]} {
        \\        puts -nonewline $s ok
        \\        close $s
        \\        set ::done 1
        \\    }
        \\}
        \\set got 0
        \\set l [socket -server accept -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $l -sockname] 2]]
        \\fconfigure $c -translation binary -blocking 0 -buffering none
        \\puts -nonewline $c [string repeat x 6000000]
        \\set waits [expr {[chan pending output $c] > 0}]
        \\close $c write
        \\set late [after 20000 {set ::done late}]
        \\vwait done
        \\after cancel $late
        \\fconfigure $c -blocking 1
        \\set answer [read $c]
        \\set out "waits $waits got $got eof $done answer $answer"
        \\close $c; close $l
        \\set out
    );
    const waits = "waits 1 ".len;
    if (@import("builtin").os.tag != .windows) try t.expectEqualStrings("waits 1 ", out[0..waits]);
    try t.expectEqualStrings("got 6000000 eof 1 answer ok", out[waits..]);
    // A write after the half close fails at once, also while the rest
    // still waits, and a full close then writes the rest.
    try t.expectEqualStrings("1 got 3000000", try ev(&it,
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    after 200 [list fileevent $s readable [list take $s]]
        \\}
        \\proc take s {
        \\    incr ::got [string length [read $s]]
        \\    if {[eof $s]} { close $s; set ::done 1 }
        \\}
        \\set got 0
        \\set l [socket -server accept -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $l -sockname] 2]]
        \\fconfigure $c -translation binary -blocking 0 -buffering none
        \\puts -nonewline $c [string repeat y 3000000]
        \\close $c write
        \\set bad [catch {puts -nonewline $c more}]
        \\close $c
        \\set late [after 20000 {set ::done late}]
        \\vwait done
        \\after cancel $late
        \\close $l
        \\set out "$bad got $got"
    ));
}

test "a close of the read side with input that waits keeps the output" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    @import("testkit.zig").trueEvents(&it);
    // The peer sends one line before the close of the read side, and one
    // after it. Windows and macOS would reset the connection for them, if the
    // socket itself took no input any more. The peer reads all before the
    // close, as a close with unread input is a reset on each system.
    try t.expectEqualStrings("got 200000 all read 1", try ev(&it,
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0 -buffering none
        \\    puts $s early
        \\    set ::peer $s
        \\}
        \\proc take s {
        \\    incr ::got [string length [read $s]]
        \\    if {$::got == 200000} { set ::done all } elseif {[eof $s]} { set ::done cut }
        \\}
        \\set got 0
        \\set l [socket -server accept -myaddr 127.0.0.1 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $l -sockname] 2]]
        \\fconfigure $c -translation binary -buffering none
        \\fileevent $c readable {set ready 1}
        \\set late [after 20000 {set ::done late; set ::ready late; set ::peer late}]
        \\vwait ready
        \\close $c read
        \\set shut [catch {read $c}]
        \\puts -nonewline $c [string repeat x 100000]
        \\puts $peer later
        \\after 100 {set go 1}; vwait go
        \\puts -nonewline $c [string repeat y 100000]
        \\flush $c
        \\fileevent $peer readable [list take $peer]
        \\vwait done
        \\after cancel $late
        \\close $c; close $peer; close $l
        \\set out "got $got $done read $shut"
    ));
}

test "the time limit of an interpreter ends a read that blocks" {
    try limitEndsWaits(false);
}

test "the time limit of a child with a heap of its own ends a read that blocks" {
    // The parent and the child have a record each of a channel that they share.
    try limitEndsWaits(true);
}

fn limitEndsWaits(own_heap: bool) !void {
    if (!tcl.sys.supported or !tcl.fsroot.supported) return error.SkipZigTest;
    const clock = struct {
        fn now(_: ?*anyopaque) i64 {
            return @intCast(@divFloor(std.Io.Clock.real.now(t.io).toNanoseconds(), 1000));
        }
        fn sleep(_: ?*anyopaque, us: i64) void {
            t.io.sleep(.fromMicroseconds(us), .awake) catch {};
        }
    };
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    it.child_own_heap = own_heap;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket) | @backingInt(cap.interp) | @backingInt(cap.clock) | @backingInt(cap.file));
    it.hosts.clock = .{ .now = clock.now };
    it.hosts.event = .{ .now = clock.now, .sleep = clock.sleep };
    // A child gets its channel commands with the files of its parent.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    // A server that takes the connection and sends nothing. The child
    // reads from it with a channel that blocks, and has 300 ms.
    try t.expectEqualStrings("{1 {time limit exceeded}} {0 early} {1 {time limit exceeded}} 1", try ev(&it,
        \\proc pair {} {
        \\    set ::keep {}
        \\    set l [socket -server {apply {{s a p} {set ::keep $s}}} -myaddr 127.0.0.1 0]
        \\    set c [socket 127.0.0.1 [lindex [fconfigure $l -sockname] 2]]
        \\    vwait ::keep
        \\    close $l
        \\    catch {interp delete k}
        \\    interp create k
        \\    interp transfer {} $c k
        \\    return $c
        \\}
        \\proc lim {ms} {
        \\    set end [expr {[clock milliseconds] + $ms}]
        \\    interp limit k time -seconds [expr {$end / 1000}] -milliseconds [expr {$end % 1000}]
        \\}
        \\set t0 [clock milliseconds]
        \\set c [pair]; lim 300
        \\lappend out [list [catch {k eval [list gets $c]} m] $m]
        \\close $::keep
        \\# A line that is there is read, with the limit.
        \\set c [pair]; lim 3000
        \\puts $::keep early; flush $::keep
        \\lappend out [list [catch {k eval [list gets $c]} m] $m]
        \\close $::keep
        \\# The command of the limit gives more time once: the wait goes on.
        \\set c [pair]; lim 200; set n 0
        \\interp limit k time -command {if {[incr ::n] == 1} {lim 200}}
        \\lappend out [list [catch {k eval [list gets $c]} m] $m]
        \\close $::keep
        \\interp delete k
        \\lappend out [expr {$n >= 2 && [clock milliseconds] - $t0 < 5000}]
    ));
    // The peer reads nothing: a write and the last flush of a deleted child
    // end with the limit, and no script uses the channel in the wait.
    try t.expectEqualStrings("{1 {time limit exceeded}} {{1 {channel C waits in a read or a write}}} 1 1", try ev(&it,
        \\set out {}; set seen {}
        \\set big [string repeat x 9000000]
        \\set t0 [clock milliseconds]
        \\set c [pair]; interp share k $c {}; lim 300
        \\interp limit k time -command {
        \\    # The parent holds the socket too, so its script can name it.
        \\    foreach s {{puts C x} {puts -nonewline C [binary format H* 00ff]} {flush C} {close C} {read C 1} {gets C} {eof C} {fconfigure C -blocking 0} {fileevent C readable {}} {interp transfer k C {}} {interp share {} C k}} {
        \\        lappend seen [list [catch [string map [list C $c] $s] m] [string map [list "\"$c\"" C] $m]]
        \\    }
        \\}
        \\lappend out [list [catch {k eval [list puts -nonewline $c $big]} m] $m] [lsort -unique $seen]
        \\interp delete k; close $::keep; catch {close $c}
        \\lappend out [expr {[clock milliseconds] - $t0 < 5000}]
        \\# The child leaves output with no wait, and the delete ends too.
        \\set c [pair]; lim 1500
        \\k eval [list fconfigure $c -blocking 0 -buffersize 1000000]
        \\catch {k eval [list puts -nonewline $c $big]}
        \\catch {k eval [list fconfigure $c -blocking 1]}
        \\interp delete k; close $::keep
        \\lappend out [expr {[clock milliseconds] - $t0 < 9000}]
    ));
    // A slow peer gets each byte, with a limit that comes many times. A
    // connect with a limit works, and gives the error of a refused one.
    try t.expectEqualStrings("1 {1 {couldn't open socket: connection refused}} 1", try ev(&it,
        \\set out {}; set got {}; set data {}
        \\for {set i 0} {$i < 100000} {incr i} {append data [format %07d, $i]}
        \\set c [pair]; lim 100
        \\fconfigure $::keep -blocking 0 -translation binary
        \\interp limit k time -command {append got [read $::keep]; lim 20}
        \\k eval [list puts -nonewline $c $data]; k eval [list close $c]
        \\fconfigure $::keep -blocking 1; append got [read $::keep]; close $::keep
        \\lappend out [expr {$got eq $data}]
        \\interp delete k; interp create k; lim 5000
        \\set l [socket -server {apply {{s a p} {}}} -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $l -sockname] 2]
        \\set ok [k eval [list fconfigure [k eval [list socket 127.0.0.1 $port]] -blocking]]
        \\close $l
        \\lappend out [list [catch {k eval [list socket 127.0.0.1 $port]} m] $m] $ok
        \\interp delete k
        \\set out
    ));
}
