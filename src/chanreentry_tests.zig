//! Tests of channels whose record changes under a command that uses it: a
//! move to another thread, and a handler of `chan create` or `chan push`
//! that reads, writes, or closes the channel that calls it. Each test
//! compares the data that the script gets, so bytes of a freed or an
//! unwritten buffer fail it also when the program does not crash.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;
const Cap = tcl.interp.Capability;
const ev = @import("testkit.zig").eval;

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

    fn init(b: *Bench, version: tcl.interp.TclVersion, more: u64) !void {
        b.tmp = t.tmpDir(.{});
        errdefer b.tmp.cleanup();
        try b.it.init(t.allocator);
        errdefer b.it.deinit();
        try b.it.setTclVersion(version);
        b.it.hosts.event = .{ .now = host.now, .sleep = host.sleep };
        var buf: [256]u8 = undefined;
        try tcl.fsroot.setRoot(&b.it, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{b.tmp.sub_path}));
        try b.it.allow(@backingInt(Cap.file) | @backingInt(Cap.channels) | more);
    }

    fn deinit(b: *Bench) void {
        b.it.deinit();
        b.tmp.cleanup();
    }
};

/// Runs `script` at both levels of Tcl, and compares its result.
fn both(more: u64, want: []const u8, script: []const u8) !void {
    if (comptime !tcl.interp.chan_supported or !tcl.fsroot.supported) return error.SkipZigTest;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var b: Bench = undefined;
        try b.init(v, more);
        defer b.deinit();
        try t.expectEqualStrings(want, try ev(&b.it, script));
    }
}

const threads = @backingInt(Cap.thread) | @backingInt(Cap.socket) | @backingInt(Cap.event);

test "chan reentry: thread::transfer of a channel with an encoding outlives its first thread (#2597)" {
    if (!tcl.thread.supported) return error.SkipZigTest;
    // The name and the table of the encoding are in the heap of the
    // thread that set them.
    try both(threads, "cp1252 \u{20ac}uro cp1252",
        \\set f [open e.txt w]; fconfigure $f -translation binary; puts -nonewline $f \x80uro; close $f
        \\set t [thread::create]
        \\set r [thread::create -joinable]
        \\set f [thread::send $r {set f [open e.txt]; fconfigure $f -encoding [string cat cp 1252]; set f}]
        \\thread::send $r [list thread::transfer $t $f]
        \\thread::release $r; thread::join $r
        \\set out [thread::send $t [list fconfigure $f -encoding]]
        \\lappend out [thread::send $t [list read $f]] [thread::send $t [list fconfigure $f -encoding]]
    );
}

test "chan reentry: thread::transfer of a UDP channel outlives its first thread (#2597)" {
    if (!tcl.thread.supported) return error.SkipZigTest;
    try both(threads, "{127.0.0.1 9} 0",
        \\set t [thread::create]
        \\set r [thread::create -joinable]
        \\set s [thread::send $r {ztcl::socket udp -myport 0 127.0.0.1 9}]
        \\thread::send $r [list thread::transfer $t $s]
        \\thread::release $r; thread::join $r
        \\set out [list [thread::send $t [list fconfigure $s -remote]]]
        \\lappend out [catch {thread::send $t [list fconfigure $s]}]
    );
}

test "chan reentry: thread::transfer of a channel in a background fcopy is an error (#2597)" {
    if (!tcl.thread.supported) return error.SkipZigTest;
    try both(threads, "1 {channel \"F\" is busy} 1",
        \\set f [open a.txt w]; puts $f hello; close $f
        \\set f [open a.txt]; set g [open b.txt w]
        \\fcopy $f $g -command list
        \\set t [thread::create]
        \\set r [catch {thread::transfer $t $f} m]
        \\list $r [string map [list $f F] $m] [expr {$f in [file channels]}]
    );
}

test "chan reentry: a handler that closes its channel in the last flush closes it one time (#2597)" {
    // The close of the outer command must not close the new file, whose
    // descriptor has the number of the closed one.
    try both(0, "1 {} hi {data for x2}",
        \\proc h {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize write}}
        \\  write {if {[incr ::n] == 1} {set ::r [catch {close $::c}]; set ::v [open v.txt w]}; return [lindex $args 0]}
        \\}}
        \\set c [open x2.txt w]; chan push $c h
        \\puts -nonewline $c "data for x2"; close $c
        \\set out [list $r [puts -nonewline $v hi]]; close $v
        \\foreach n {v.txt x2.txt} {set f [open $n]; lappend out [read $f]; close $f}
        \\set out
    );
}

test "chan reentry: the finalize method of a closed channel finds no channel (#2597)" {
    try both(0, "0 {can not find channel named \"C\"} 1",
        \\proc h {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize watch write}}
        \\  finalize {incr ::n; catch {close $ch} ::m; set ::l [expr {$ch in [chan names]}]}
        \\}}
        \\set c [chan create write h]; close $c
        \\list $l [string map [list $c C] $m] $n
    );
}

test "chan reentry: a read handler that reads its channel leaves no unwritten bytes (#2597)" {
    try both(0, "100000 0",
        \\proc h {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize watch read}}
        \\  read {if {[incr ::n] == 1} {for {set i 0} {$i < 6} {incr i} {read $ch 60000}}; string repeat z [lindex $args 0]}
        \\}}
        \\set c [chan create read h]
        \\fconfigure $c -translation binary -buffersize 60000
        \\set d [read $c 100000]; close $c
        \\list [string length $d] [regexp -all {[^z]} $d]
    );
}

test "chan reentry: a long read through zlib keeps no buffer of a fill (#2597)" {
    if (comptime !tcl.interp.chan_supported or !tcl.fsroot.supported) return error.SkipZigTest;
    var b: Bench = undefined;
    try b.init(.v9_1, 0);
    defer b.deinit();
    // The text does not compress well, so a fill gives some KB, and the
    // buffer of a fill has 1 MB. One command reads it all.
    _ = try ev(&b.it,
        \\set x 1; set d {}
        \\for {set i 0} {$i < 100000} {incr i} {set x [expr {($x * 1103515245 + 12345) % 2147483648}]; append d [format %08x $x]}
        \\set f [open z.gz wb]; puts -nonewline $f [zlib gzip $d]; close $f
        \\set f [open z.gz rb]; zlib push gunzip $f; fconfigure $f -translation binary -buffersize 1000000
    );
    const before = b.it.heap.bytes;
    b.it.heap.stats.peak_bytes = before;
    try t.expectEqualStrings("800000", try ev(&b.it, "string length [read $f]"));
    try t.expect(b.it.heap.stats.peak_bytes - before < 16 << 20);
}

test "chan reentry: a finalize method that opens channels at the end of an interpreter (#2597)" {
    try both(@backingInt(Cap.interp), "0 60 0",
        \\interp create k
        \\proc count {} {incr ::made}
        \\proc failed {} {incr ::bad}
        \\set made 0; set bad 0
        \\interp alias k count {} count; interp alias k failed {} failed
        \\k eval {
        \\  proc h {cmd ch args} {
        \\    if {$cmd eq "finalize" && [incr ::n] < 4} {for {set i 0} {$i < 20} {incr i} {if {[catch {chan create read h}]} {failed} else {count}}}
        \\    return {initialize finalize watch read}
        \\  }
        \\  for {set i 0} {$i < 4} {incr i} {chan create read h}
        \\  set n 0
        \\}
        \\interp delete k
        \\list $made $bad [llength [interp children]]
    );
}

test "chan reentry: a write handler that writes to its channel keeps each byte in order (#2597)" {
    // The handler takes 10 bytes in each call, and writes 200,000 bytes in
    // the first, which grow the write buffer.
    try both(0, "200 200000 xxxxxxxxxx 1",
        \\proc h {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize watch write}}
        \\  write {
        \\    set s [lindex $args 0]
        \\    if {[incr ::n] == 1} {puts -nonewline $ch [string repeat y 200000]; set s [string range $s 0 9]}
        \\    append ::got $s
        \\    return [string length $s]
        \\  }
        \\}}
        \\set c [chan create write h]
        \\fconfigure $c -buffering full -buffersize 1000000 -translation binary
        \\puts -nonewline $c [string repeat x 200]; flush $c; close $c
        \\list [regexp -all x $got] [regexp -all y $got] [string range $got 0 9] [regexp {^x+y+$} $got]
    );
}

test "chan reentry: bytes that wait after a nested write go out one time (#2597)" {
    // The nested flush writes the bytes of the outer write too, as in Tcl.
    // Its last write gets EAGAIN, and the outer write then takes all of
    // its bytes.
    try both(0, "xxxxxxxxxxxxNNNN",
        \\proc h {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize watch write}}
        \\  write {
        \\    set s [lindex $args 0]
        \\    if {[incr ::n] == 1} {puts -nonewline $ch NNNN; flush $ch}
        \\    if {[string match N* $s] && [incr ::e] == 1} {return -code error EAGAIN}
        \\    append ::got $s
        \\    return [string length $s]
        \\  }
        \\}}
        \\set c [chan create write h]; fconfigure $c -translation binary
        \\puts -nonewline $c xxxxxx; flush $c; close $c
        \\set got
    );
}

test "fcopy: one channel is the input and the output (#2597)" {
    // Each write drops the bytes that the channel read ahead, so the place
    // in the read buffer went past its end.
    try both(0, "{100 200 200 6789} {10 20 100 6789} {5000 10000 20000 6789} {5000 10000 20000 6789} {5000 10000 20000 6789}",
        \\proc t {n args} {
        \\    set f [open a.txt w+]; fconfigure $f {*}[lindex $args 0]
        \\    puts -nonewline $f [string repeat 0123456789 [expr {$n / 10}]]; flush $f; seek $f 0
        \\    set r [fcopy $f $f {*}[lrange $args 1 end]]; set p [tell $f]; close $f
        \\    set f [open a.txt]; set s [read $f]; close $f
        \\    lappend ::out [list $r $p [string length $s] [string range $s end-3 end]]
        \\}
        \\t 100 {}
        \\t 100 {} -size 10
        \\t 20000 {} -size 5000
        \\t 20000 {-translation binary} -size 5000
        \\t 20000 {-encoding cp1252} -size 5000
        \\set out
    );
}

test "fcopy: a script of the output reads the input during the copy (#2597)" {
    // The copy has its own bytes, so a read moves none of them, and another
    // copy of a channel that a copy uses is an error, as in Tcl.
    try both(0, "20000 1 1 1",
        \\proc h {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize watch write}}
        \\  write {
        \\    if {[incr ::n] == 1} {
        \\      catch {read $::in 3}
        \\      lappend ::r [catch {fcopy $::in $ch} m] [string match {channel * is busy} $m]
        \\    }
        \\    append ::got [lindex $args 0]
        \\    return [string length [lindex $args 0]]
        \\  }
        \\}}
        \\set text [string repeat abcd 5000]
        \\set f [open a.txt w]; puts -nonewline $f $text; close $f
        \\set in [open a.txt]; set c [chan create write h]; fconfigure $c -translation binary
        \\list [fcopy $in $c] [expr {$got eq $text}] {*}$r
    );
}

const loops = @backingInt(Cap.event) | @backingInt(Cap.interp);

const dying = "interp create k; interp alias k die {} interp delete k; k eval {";
const waits = "}; after 20 {set done 1}; list [catch {vwait done} m] $m [interp exists k]";

test "chan reentry: a background fcopy whose callback deletes its interpreter (#2597)" {
    try both(loops, "0 {} 0", dying ++
        \\
        \\  lassign [chan pipe] r w; puts $w hello; close $w
        \\  lassign [chan pipe] r2 w2
        \\  fcopy $r $w2 -command {die ;#}
        \\
    ++ waits);
}

test "chan reentry: a background fcopy whose channel handler deletes its interpreter (#2597)" {
    inline for ([_][]const u8{ "read", "write" }) |m| try both(loops, "0 {} 0", dying ++ "set m " ++ m ++
        \\
        \\  proc h {cmd ch args} {
        \\    if {$cmd eq $::m} {die}
        \\    switch $cmd {
        \\      initialize {return {initialize finalize watch read write}}
        \\      read {return abc}
        \\      write {return [string length [lindex $args 0]]}
        \\    }
        \\  }
        \\  fcopy [chan create read h] [chan create write h] -size 10 -command list
        \\
    ++ waits);
}

test "chan reentry: an event that a script adds after the delete of its interpreter (#2597)" {
    const pipes = "lassign [chan pipe] r w; puts $w hello; flush $w; lassign [chan pipe] r2 w2; ";
    inline for ([_][]const u8{
        "after 10 [die]",
        "after idle [die]",
        "fileevent $r readable \"set x [die]\"",
        "fcopy $r $w2 -command \"list [die]\"",
    }) |last| try both(loops, "0 {} 0", "interp create k; interp alias k die {} interp delete k; catch {k eval {" ++ pipes ++ last ++ "}}; after 20 {set done 1}; list [catch {vwait done} m] $m [interp exists k]");
    // The handler of the copy ends well, and the step then adds the next.
    try both(loops, "0 {} 0",
        \\interp create k; interp alias k die {} interp delete k
        \\k eval {
        \\  proc h {cmd ch args} {switch $cmd {
        \\    initialize {return {initialize finalize watch read write}}
        \\    read {return abc}
        \\    write {return [string length [lindex $args 0]][die]}
        \\  }}
        \\  fcopy [chan create read h] [chan create write h] -command list
        \\}
        \\after 20 {set done 1}; list [catch {vwait done} m] $m [interp exists k]
    );
}

test "chan reentry: a transform that deletes its interpreter in a write of the event loop (#2597)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    try both(loops, "0 {} 0", dying ++
        \\
        \\  proc h {cmd ch args} {
        \\    if {$cmd eq "write"} {die}
        \\    switch $cmd {
        \\      initialize {return {initialize finalize write}}
        \\      write {return [lindex $args 0]}
        \\    }
        \\  }
        \\  lassign [chan pipe] r w
        \\  chan push $w h
        \\  fconfigure $w -blocking 0
        \\  fileevent $w writable {puts $w hello; fileevent $w writable {}; flush $w}
        \\
    ++ waits);
}

test "chan reentry: the channels of a background fcopy are busy (#2597)" {
    try both(loops, "{error reading \"R\": E} {error writing \"W\": E} -1 abc",
        \\lassign [chan pipe] r w; puts $w abc; close $w
        \\lassign [chan pipe] r2 w2
        \\fcopy $r $w2 -command {set done}
        \\set out {}
        \\foreach s {{gets $r} {puts $w2 x}} {
        \\  catch $s m
        \\  lappend out [string map [list $r R $w2 W {file busy} E {device or resource busy} E] $m]
        \\}
        \\lappend out [tell $r]
        \\after 1000 {set done 1}
        \\vwait done
        \\close $w2
        \\lappend out [gets $r2]
    );
}

test "chan reentry: a transform that keeps its bytes after a driver gave EAGAIN (#2597)" {
    // The event loop writes the bytes again. The transform gives none, and
    // the write ends.
    try both(loops, "{T abc} {R abc} {T abc} {R abc}",
        \\proc R {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize watch write}}
        \\  write {
        \\    lappend ::log [list R [lindex $args 0]]
        \\    if {[incr ::rw] == 1} {return -code error EAGAIN}
        \\    return [string length [lindex $args 0]]
        \\  }
        \\}}
        \\proc T {cmd ch args} {switch $cmd {
        \\  initialize {return {initialize finalize write flush}}
        \\  write {
        \\    lappend ::log [list T [lindex $args 0]]
        \\    if {[incr ::tw] > 9} {error loop}
        \\    if {$::tw == 1} {return [lindex $args 0]}
        \\    append ::held [lindex $args 0]; return {}
        \\  }
        \\  flush {set h $::held; set ::held {}; return $h}
        \\}}
        \\set held {}
        \\set c [chan create write R]
        \\fconfigure $c -blocking 0 -translation binary -buffering none
        \\chan push $c T
        \\puts -nonewline $c abc
        \\catch {chan postevent $c write}
        \\after 20 {set done 1}; vwait done
        \\close $c
        \\set log
    );
}
