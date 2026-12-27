//! Tests of channels: `read`, `gets`, line ends, `chan create`, `chan
//! push`, `fcopy`, and command pipes.
//!
//! The encodings of a channel are in encoding_tests.zig, and sockets in
//! sockets_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const collect = testkit.collect;
const tmpFolder = testkit.tmpFolder;
const removeFolder = testkit.removeFolder;

test "puts writes to the output of the embedder" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.output = .{ .ctx = &out, .write = collect };
    _ = try it.eval("puts hello; puts -nonewline a; puts stdout b");
    try std.testing.expectEqualStrings("hello\nab\n", out.items);
}

test "a background fcopy ends at the close of its channel, and leaves the name to the next open" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.event));
    testkit.fakeEvents(&it);
    // The first copy ends with its channels, before its first step: the
    // second copy has the same names, and only its callback runs.
    const r = try it.eval(
        \\set f [open src w]; puts -nonewline $f [string repeat x 5000]; close $f
        \\set a [open src]; set b [open dst w]
        \\fcopy $a $b -command {lappend ::got old}
        \\close $a; close $b
        \\set c [open src]; set d [open dst w]
        \\fcopy $c $d -command {lappend ::got}
        \\vwait got
        \\close $c; close $d
        \\list [expr {$a eq $c && $b eq $d}] $got [file size dst]
    );
    try std.testing.expectEqualStrings("1 5000 5000", try it.str(r));
}

test "read N counts characters, and a CR LF split by a read or a fill is one line end" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // Lines of each length from 1 to 13 with a character of 2 bytes, and
    // a lone CR at the end. Each count from 1 to 40, and the counts near
    // 4,096, read the file in pieces, with buffers of several sizes, so a
    // CR LF falls at each boundary of a read and of a fill. Each piece
    // before the end has n characters, the last read sets eof, and the
    // pieces join to the text of one whole read.
    try std.testing.expectEqualStrings("", try it.str(try it.eval(crlf_read_script)));
}

const crlf_read_script =
    \\set text ""
    \\for {set i 0} {$i < 120} {incr i} { append text "l[string repeat x [expr {$i % 13}]]é\r\n" }
    \\append text "end\r"
    \\set f [open crlf-read-test.txt w]
    \\fconfigure $f -translation lf -encoding utf-8
    \\puts -nonewline $f $text
    \\close $f
    \\set bad {}
    \\set counts {}
    \\for {set n 1} {$n <= 40} {incr n} { lappend counts $n }
    \\lappend counts 1000 1023 1024 1025 4095 4096 4097
    \\foreach tr {auto crlf} map {{\r\n \n \r \n} {\r\n \n}} {
    \\    set want [string map $map $text]
    \\    foreach size {1 2 3 7 16 4096} {
    \\        foreach n $counts {
    \\            set f [open crlf-read-test.txt r]
    \\            fconfigure $f -translation $tr -encoding utf-8 -buffersize $size
    \\            set got ""
    \\            while {1} {
    \\                set d [read $f $n]
    \\                append got $d
    \\                if {[eof $f]} break
    \\                if {[string length $d] != $n} { lappend bad "$tr $size $n: a read of [string length $d]"; break }
    \\            }
    \\            close $f
    \\            if {$got ne $want} { lappend bad "$tr $size $n: [string length $got] characters, [string length $want] in the text" }
    \\        }
    \\    }
    \\}
    \\file delete crlf-read-test.txt
    \\set bad
;

test "a file writes the line end of the platform, and binary reads back as lf" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval(try testkit.ownIn(it.alloc(), "file mkdir .zig-cache/ztcl-crlf-test"));
    const r = try it.str(try it.eval(try testkit.ownIn(it.alloc(),
        \\set d .zig-cache/ztcl-crlf-test
        \\set f [open $d/a.txt w]; puts $f hello; close $f
        \\set r [list [file size $d/a.txt]]
        \\set f [open $d/a.txt]; lappend r [gets $f]; chan configure $f -translation binary; lappend r [chan configure $f -translation]; close $f
        \\set f [open $d/b.bin wb]; puts $f x; close $f; lappend r [file size $d/b.bin]
        \\set f [open $d/c.txt w+]; lappend r [chan configure $f -translation]; close $f
        \\set r
    )));
    // Tcl on Windows writes crlf by default, and lf elsewhere.
    const want = if (@import("builtin").os.tag == .windows) "7 hello lf 2 {auto crlf}" else "6 hello lf 2 {auto lf}";
    try std.testing.expectEqualStrings(want, r);
    _ = try it.eval(try testkit.ownIn(it.alloc(), "file delete -force .zig-cache/ztcl-crlf-test"));
}

test "read with a count of an encoding of a table counts a CR LF as one character" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
    const r = try it.eval(
        \\set out {}
        \\foreach e {iso2022-jp utf-8} {
        \\    set f [open e.txt w]
        \\    fconfigure $f -encoding $e -translation crlf
        \\    puts -nonewline $f "ab\ncd\nef"
        \\    close $f
        \\    set f [open e.txt r]
        \\    fconfigure $f -encoding $e
        \\    lappend out [read $f 5] [read $f]
        \\    close $f
        \\}
        \\set out
    );
    try std.testing.expectEqualStrings("{ab\ncd} {\nef} {ab\ncd} {\nef}", try it.str(r));
}

test "a write after gets on a file of r+ goes after the line (#2383)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // As tclsh: the write replaces the bytes after the line, and the next
    // gets reads on from the end of the write.
    try std.testing.expectEqualStrings("aaaa,5,bb,aaaa|XYbb|cccc|", try it.str(try it.eval(
        \\set f [open t.txt w]; puts -nonewline $f aaaa\nbbbb\ncccc\n; close $f
        \\set f [open t.txt r+]; fconfigure $f -translation binary
        \\set r [gets $f],[tell $f]; puts -nonewline $f XY; append r ,[gets $f]; close $f
        \\set f [open t.txt rb]; append r ,[string map {\n |} [read $f]]; close $f; set r
    )));
}

test "chan truncate, chan isbinary, and the messages of chan (#690, #692)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try std.testing.expectEqualStrings("4 2 6 2", try it.str(try it.eval(
        \\set f [open t.txt w]; puts -nonewline $f 0123456789; chan truncate $f 4; close $f
        \\set r [file size t.txt]
        \\set f [open t.txt r+]; seek $f 2; chan truncate $f; lappend r [file size t.txt]
        \\puts -nonewline $f abcd; chan tr $f; close $f; lappend r [file size t.txt]
        \\set f [open t.txt r]; seek $f 2; set t [tell $f]; close $f; lappend r $t
    )));
    try std.testing.expectEqualStrings("{unknown or ambiguous subcommand \"bogus\": must be blocked, close, configure, copy, create, eof, event, flush, gets, names, pending, pipe, pop, postevent, push, puts, read, seek, tell, or truncate} {TCL LOOKUP SUBCOMMAND bogus}", try it.str(try it.eval("catch {chan bogus} m o; list $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("wrong # args: should be \"chan close channelId ?direction?\"", try it.str(try it.eval("catch {chan close} m; set m")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("set f [open t.txt w]; set r [chan isbinary $f]; fconfigure $f -translation binary; lappend r [chan isbinary $f]; close $f; set r")));
    for ([_][2][]const u8{
        .{ "chan close", "wrong # args: should be \"chan close channel ?direction?\"" },
        .{ "chan puts", "wrong # args: should be \"chan puts ?-nonewline? ?channel? string\"" },
        .{ "chan blocked", "wrong # args: should be \"chan blocked channel\"" },
        .{ "chan event stdin", "wrong # args: should be \"chan event channel event ?script?\"" },
    }) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m; set m", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "fconfigure reads -blocking, -buffering, and -encoding as tclsh 8.6.16 (#2599)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // -blocking takes the words 0 and 1, and the words true/false/yes/no/
    // on/off with their unique prefixes, and no other number: a number
    // such as 2 or 0x1 is TCL VALUE BOOLEAN. -buffering takes a unique
    // prefix of full, line, and none. A name of an encoding is quoted as
    // one element of the errorcode.
    try std.testing.expectEqualStrings(
        "{1 {} -} {1 {} -} {1 {} -} {1 {} -} {1 {} -}" ++
            " {0 {expected boolean value but got \"2\"} {TCL VALUE BOOLEAN}}" ++
            " {0 {expected boolean value but got \"0x1\"} {TCL VALUE BOOLEAN}}" ++
            " {0 {expected boolean value but got \"1.0\"} {TCL VALUE BOOLEAN}}" ++
            " {0 {expected boolean value but got \" 1\"} {TCL VALUE BOOLEAN}}" ++
            " {1 {}} {1 {}} {1 {}} {1 {}} {1 {}} {1 {}} {1 {}}" ++
            " {0 {bad value for -buffering: must be one of full, line, or none}}" ++
            " {{unknown encoding \"5 6 7\"} {TCL LOOKUP ENCODING {5 6 7}}}",
        try it.str(try it.eval(
            \\set ::f [open t.txt w]
            \\proc t {v} {catch {fconfigure $::f -blocking $v} m o; list [expr {$m eq ""}] $m [expr {$m ne "" ? [dict get $o -errorcode] : "-"}]}
            \\proc b {v} {catch {fconfigure $::f -buffering $v} m; list [expr {$m eq ""}] $m}
            \\proc e {v} {catch {fconfigure $::f -encoding $v} m o; list $m [dict get $o -errorcode]}
            \\set r {}
            \\lappend r [t 0] [t 1] [t true] [t off] [t t] [t 2] [t 0x1] [t 1.0] [t " 1"]
            \\lappend r [b f] [b fu] [b full] [b l] [b n] [b non] [b none] [b x]
            \\lappend r [e "5 6 7"]
            \\close $::f
            \\set r
        )),
    );
}

test "seek on a pipe says invalid seek, as tclsh 8.6.16 (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings(
        "POSIX ESPIPE {invalid seek}",
        try it.str(try it.eval(
            \\lassign [chan pipe] a b
            \\catch {seek $a 0} m o
            \\close $a
            \\close $b
            \\dict get $o -errorcode
        )),
    );
}

test "gets and read after the end of a file find the lines that a writer appended" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The results of tclsh 8.6.16 for the same script.
    try std.testing.expectEqualStrings("one -1 1 1 4 more 0 -1 1 {x1\n} 1 x2 1 {} 1", try it.str(try it.eval(
        \\set w [open t.log w]; puts $w one; flush $w
        \\set r [open t.log r]
        \\set out [list [gets $r] [gets $r line] [eof $r]]
        \\puts $w more; flush $w
        \\lappend out [eof $r] [gets $r line] $line [eof $r] [gets $r line] [eof $r]
        \\puts $w x1; flush $w
        \\lappend out [read $r] [eof $r]
        \\puts -nonewline $w x2; flush $w
        \\lappend out [read $r] [eof $r] [read $r 3] [eof $r]
    )));
    // A channel that does not block: a partial line waits for its end.
    try std.testing.expectEqualStrings("-1 1 0 3 nb1 0 -1 0 1 7 partial", try it.str(try it.eval(
        \\fconfigure $r -blocking 0
        \\set out [list [gets $r line] [eof $r] [fblocked $r]]
        \\puts $w nb1; flush $w
        \\lappend out [gets $r line] $line [eof $r]
        \\puts -nonewline $w part; flush $w
        \\lappend out [gets $r line] [eof $r] [fblocked $r]
        \\puts $w ial; flush $w
        \\lappend out [gets $r line] $line
    )));
    // The end at the -eofchar character stays.
    try std.testing.expectEqualStrings("1 -1 1 -1 1", try it.str(try it.eval(
        \\close $r; set r [open t.log r]; fconfigure $r -eofchar Z
        \\puts -nonewline $w "aZb\n"; flush $w
        \\read $r
        \\set out [list [eof $r] [gets $r line] [eof $r]]
        \\puts $w after; flush $w
        \\lappend out [gets $r line] [eof $r]
        \\close $r; close $w; set out
    )));
}

test "chan create and chan postevent give the results of tclsh 8.6.16 (#690)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    // The script and the result come from tclsh 8.6.16.
    const got = try it.str(try it.eval(
        \\proc e {s} {set r [catch {uplevel 1 $s} m o]; set ec [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : "-"}]; return [list $r $m $ec]}
        \\set ::log {}
        \\proc drv {cmd c args} {
        \\    lappend ::log [list $cmd {*}$args]
        \\    switch $cmd {
        \\        initialize {return {initialize finalize watch read write seek configure cget cgetall blocking}}
        \\        read {
        \\            set n [lindex $args 0]
        \\            set d [string range $::data 0 [expr {$n-1}]]
        \\            set ::data [string range $::data $n end]
        \\            return $d
        \\        }
        \\        write {append ::out [lindex $args 0]; return [string length [lindex $args 0]]}
        \\        seek {return 42}
        \\        cget {return bar}
        \\        cgetall {return {-foo bar}}
        \\    }
        \\}
        \\set ::data "line1\nline2\n"
        \\set ::out ""
        \\set c [chan create {read write} drv]
        \\set r {}
        \\lappend r [gets $c] [read $c] [eof $c]
        \\puts -nonewline $c hello; flush $c
        \\lappend r $::out [tell $c] [seek $c 10] [fconfigure $c -foo]
        \\fconfigure $c -foo baz
        \\lappend r [fconfigure $c]
        \\fconfigure $c -blocking 0
        \\chan event $c readable {set ::fired r}
        \\lappend r [e {chan postevent $c read}]
        \\update
        \\lappend r [info exists ::fired]
        \\chan event $c readable {}
        \\close $c
        \\lappend r $::log
        \\proc d4 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch read}}; if {$cmd eq "read"} {return -code error "boom"}}
        \\set c4 [chan create read d4]
        \\lappend r [e {read $c4}] [e {puts $c4 x}] [e {seek $c4 1}] [e {tell $c4}] [e {chan postevent $c4 bogus}] [e {chan postevent $c4 write}] [e {chan postevent $c4 {}}]
        \\close $c4
        \\proc d5 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch read}}; if {$cmd eq "read"} {return [string repeat x [expr {[lindex $args 0]+1}]]}}
        \\set c5 [chan create read d5]
        \\lappend r [e {read $c5 3}]
        \\close $c5
        \\proc d6 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch write}}; if {$cmd eq "write"} {return 0}}
        \\set c6 [chan create write d6]
        \\lappend r [e {puts $c6 x; flush $c6}]
        \\catch {close $c6}
        \\proc d7 {cmd c args} {if {$cmd eq "initialize"} {return {initialize finalize watch write}}; if {$cmd eq "write"} {return 1}; if {$cmd eq "finalize"} {return -code error fin}}
        \\set c7 [chan create write d7]
        \\lappend r [e {puts -nonewline $c7 abc; flush $c7}] [e {close $c7}] [e {fconfigure $c7}]
        \\proc d {m cmd c args} {if {$cmd eq "initialize"} {return $m}; return ""}
        \\lappend r [e {chan create write {d {initialize finalize watch read}}}] [e {chan create read {d {initialize finalize read}}}] [e {chan create read {d {initialize finalize watch read cget}}}] [e {chan create bogus d}] [e {chan create read {d {initialize finalize watch read x}}}]
        \\set r
    ));
    try std.testing.expectEqualStrings("line1 {line2\n} 1 hello 42 {} bar {-blocking 1 -buffering full -buffersize 4096 -encoding utf-8 -eofchar {{} {}} -translation {auto lf} -foo bar} {0 {} -} 1 {{initialize {read write}} {read 4096} {read 4096} {write hello} {seek 0 current} {seek 10 start} {cget -foo} {configure -foo baz} cgetall {blocking 0} {watch read} {watch {}} finalize} {1 boom NONE} {1 {channel \"rc1\" wasn't opened for writing} NONE} {1 {error during seek on \"rc1\": invalid argument} {POSIX EINVAL {invalid argument}}} {0 -1 -} {1 {bad event \"bogus\": must be read or write} {TCL LOOKUP INDEX event bogus}} {1 {tried to post events channel \"rc1\" is not interested in} NONE} {1 {bad event list: is empty} NONE} {1 {read delivered more than requested} NONE} {1 {write wrote nothing} NONE} {0 {} -} {1 fin NONE} {1 {can not find channel named \"rc4\"} {TCL LOOKUP CHANNEL rc4}} {1 {chan handler \"d {initialize finalize watch read}\" lacks a \"write\" method} NONE} {1 {chan handler \"d {initialize finalize read}\" does not support all required methods} NONE} {1 {chan handler \"d {initialize finalize watch read cget}\" supports \"cget\" but not \"cgetall\"} NONE} {1 {bad mode \"bogus\": must be read or write} {TCL LOOKUP INDEX mode bogus}} {1 {chan handler \"d {initialize finalize watch read x} initialize\" returned bad method \"x\": must be blocking, cget, cgetall, configure, finalize, initialize, read, seek, watch, or write} {TCL LOOKUP INDEX method x}}", got);
}

test "chan push and chan pop give the results of tclsh 8.6.16 (#690)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The script and the result come from tclsh 8.6.16.
    const got = try it.str(try it.eval(
        \\proc e {s} {set r [catch {uplevel 1 $s} m o]; set ec [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : "-"}]; return [list $r $m $ec]}
        \\proc up {cmd h args} {
        \\    switch $cmd {
        \\        initialize {return {initialize finalize read write drain flush clear}}
        \\        read {return [string toupper [lindex $args 0]]}
        \\        write {return [string tolower [lindex $args 0]]}
        \\        drain {return "<D>"}
        \\        flush {return "<F>"}
        \\    }
        \\}
        \\set f [open x.txt w]
        \\set r [list [string match file* [chan push $f up]]]
        \\puts -nonewline $f HeLLo
        \\flush $f
        \\puts -nonewline $f AB
        \\chan pop $f
        \\puts -nonewline $f Zz
        \\close $f
        \\set fd [open x.txt rb]; lappend r [read $fd]; close $fd
        \\set f [open x.txt r]
        \\chan push $f up
        \\lappend r [read $f]
        \\seek $f 0
        \\lappend r [read $f 3]
        \\close $f
        \\proc t {cmd h args} {lappend ::h $cmd $h; if {$cmd eq "initialize"} {return {initialize finalize read write}}; return [lindex $args 0]}
        \\set f [open x.txt r+]
        \\chan push $f t
        \\chan push $f t
        \\puts -nonewline $f q; flush $f
        \\chan pop $f
        \\chan pop $f
        \\close $f
        \\lappend r $::h
        \\set s [open x.txt r]
        \\proc b1 {cmd h args} {if {$cmd eq "initialize"} {return {initialize finalize watch}}}
        \\lappend r [e {chan push $s b1}]
        \\proc b2 {cmd h args} {if {$cmd eq "initialize"} {return {initialize finalize}}}
        \\lappend r [e {chan push $s b2}]
        \\proc b3 {cmd h args} {if {$cmd eq "initialize"} {return {initialize finalize read}}}
        \\set f [open x.txt w]
        \\lappend r [e {chan push $f b3}]
        \\close $f
        \\lappend r [e {chan pop $s}] [e {chan push}] [e {chan pop}] [e {chan push nochan up}]
        \\close $s
        \\set r
    ));
    try std.testing.expectEqualStrings("1 helloab<F>Zz HELLOAB<F>ZZ<D> HEL {initialize rt2 initialize rt3 write rt3 write rt2 finalize rt3 finalize rt2} {1 {chan handler \"b1 initialize\" returned bad method \"watch\": must be clear, drain, finalize, flush, initialize, limit?, read, or write} {TCL LOOKUP INDEX method watch}} {1 {chan handler \"b2\" makes the channel inaccessible} NONE} {1 {chan handler \"b3\" makes the channel inaccessible} NONE} {0 {} -} {1 {wrong # args: should be \"chan push channel cmdprefix\"} {TCL WRONGARGS}} {1 {wrong # args: should be \"chan pop channel\"} {TCL WRONGARGS}} {1 {can not find channel named \"nochan\"} {TCL LOOKUP CHANNEL nochan}}", got);
}

test "channels: a bad code of a handler, EAGAIN, busy fcopy, and line ends of gets follow tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    // The results come from tclsh 8.6.16.
    const got = try it.str(try it.eval(
        \\set r {}
        \\proc brk {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} finalize - watch {return} }
        \\    return -code break x
        \\}
        \\set c [chan create read brk]
        \\lappend r [catch {read $c 2} m] $m
        \\close $c
        \\proc again {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} finalize - watch {return} }
        \\    error EAGAIN
        \\}
        \\set c [chan create read again]
        \\lappend r [read $c 2] [eof $c]
        \\close $c
        \\lappend r [catch {fcopy a b c} m] $m
        \\proc odd {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} }
        \\}
        \\lappend r [catch {chan create read {odd}} m]
        \\proc nolist {args} {return "a \{b"}
        \\lappend r [catch {chan create read nolist} m] $m
        \\set r
    ));
    try std.testing.expectEqualStrings("1 {chan handler returned bad code: 3} {} 0 1 {wrong # args: should be \"fcopy input output ?-size size? ?-command callback?\"} 0 1 {chan handler \"nolist initialize\" returned non-list: unmatched open brace in list}", got);
}

test "chan copy: a limit error of a reflected driver keeps its message, and open |cmd & passes the &" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    _ = try it.eval(
        \\proc spin {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch read}} finalize - watch {return} }
        \\    for {set i 0} {$i < 100000000} {incr i} {}
        \\    return x
        \\}
        \\proc sink {cmd c args} {
        \\    switch $cmd { initialize {return {initialize finalize watch write}} finalize - watch {return} }
        \\    return [string length [lindex $args 0]]
        \\}
        \\set a [chan create read spin]
        \\set b [chan create write sink]
    );
    it.compute_limit = 100_000;
    const r = it.eval("fcopy $a $b");
    try std.testing.expectError(error.TclError, r);
    try std.testing.expect(std.mem.indexOf(u8, try it.str(it.result), "invalid argument") == null);
}

test "open |cmd & reads the & as an argument, and close reaps the pid" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.exec));
    const got = try it.str(try it.eval(
        \\set f [open "|echo hi &" r]
        \\set s [gets $f]
        \\close $f
        \\set s
    ));
    try std.testing.expectEqualStrings("hi &", got);
}

test "channels: stdout and stderr write the line end of the platform, crlf on Windows (#1625)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try tcl.chan.useStdio(&it);
    const got = try it.str(try it.eval("list [fconfigure stdout -translation] [fconfigure stderr -translation]"));
    const want = if (@import("builtin").os.tag == .windows) "crlf crlf" else "lf lf";
    try std.testing.expectEqualStrings(want, got);
}

test "the -eofchar of Tcl 9 is the end character of the input only" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("{} O D {bad value for -eofchar: must be non-NUL ASCII character}", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\set l [list [fconfigure $w -eofchar]]
        \\fconfigure $r -eofchar {O {}}
        \\lappend l [fconfigure $r -eofchar]
        \\fconfigure $r -eofchar D
        \\lappend l [fconfigure $r -eofchar]
        \\foreach bad {{a b} {1 2 3} {{} a} ab} {
        \\    if {[catch {fconfigure $r -eofchar $bad} m]} {set last $m} else {lappend l $bad}
        \\}
        \\lappend l $last
        \\close $r; close $w
        \\set l
    )));
}

test "a strict read error of Tcl 9 gives the text before the error as -data" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 A 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\puts -nonewline $w A\x81; close $w
        \\fconfigure $r -encoding utf-8 -translation lf -profile strict
        \\set l [list [catch {read $r} m d] [dict get $d -data]]
        \\close $r
        \\catch {error x} m d
        \\lappend l [dict exists $d -data]
    )));
}

test "Tcl 9 writes no end character at the close of a channel" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("4", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation lf -eofchar \x1A
        \\puts $w abc
        \\close $w
        \\set n [string length [read $r]]
        \\close $r
        \\set n
    )));
}

test "Tcl 9 refuses a character above U+00FF on a binary channel" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\set l [list [catch {puts -nonewline $w \u0410}] [catch {puts -nonewline $w \xe9}]]
        \\close $w; close $r
        \\set l
    )));
}

test "open with NONBLOCK of a named pipe with no writer returns at once (#2535)" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "nbfifo");
    defer removeFolder(dir);
    var pbuf: [96:0]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&pbuf, "{s}/nb", .{dir}, 0);
    const linux = tcl.sys.os;
    if (linux.errno(linux.mknodat(linux.AT.FDCWD, path, linux.S.IFIFO | 0o600, 0)) != .SUCCESS) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set f [open {{{s}}} {{RDONLY NONBLOCK}}]
        \\set t [file type {{{s}}}]
        \\close $f
        \\set t
    , .{ path, path });
    try std.testing.expectEqualStrings("fifo", try it.str(try it.eval(script)));
}

test "a close that cannot write says only the reason, and flush says what it did" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    // tclsh 8.6.16 gives the same.
    try std.testing.expectEqualStrings("1 {broken pipe} {POSIX EPIPE {broken pipe}} 1 {error flushing \"X\": broken pipe}", try testkit.evalStr(&it,
        \\lassign [chan pipe] r w; close $r; puts $w x
        \\set out [list [catch {close $w} m o] $m [dict get $o -errorcode]]
        \\lassign [chan pipe] r w; close $r; puts $w x
        \\lappend out [catch {flush $w} m] [string map [list $w X] $m]
        \\catch {close $w}
        \\set out
    ));
}

test "the names of a full disk and of a network that is away" {
    const E = tcl.sys.Errno;
    inline for (.{ .{ "NOSPC", "ENOSPC" }, .{ "FBIG", "EFBIG" }, .{ "ROFS", "EROFS" }, .{ "NETUNREACH", "ENETUNREACH" }, .{ "HOSTUNREACH", "EHOSTUNREACH" }, .{ "IO", "EIO" } }) |c| {
        if (comptime @hasField(E, c[0]) and @import("builtin").os.tag != .windows) try std.testing.expectEqualStrings(c[1], tcl.sys.failOf(@field(E, c[0])).name);
    }
}

// Tests of the faults io-1..io-49 of the comparison with tclsh (#2599).
// Each script is the one of docs/dev/tclsh-faults.md, and its `puts`
// output is the output of tclsh.

/// Runs `script` in a fresh interpreter of a temp root with channels and
/// files, at level 8.6 (or 9.1 with `tcl9`), and compares the output of
/// `puts` with `want`.
fn expectFault(tcl9: bool, script: []const u8, want: []const u8) !void {
    if (!tcl.fsroot.supported or !tcl.sys.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    if (tcl9) try it.setTclVersion(.v9_1);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    it.output = .{ .ctx = &out, .write = collect };
    _ = try it.eval(script);
    try std.testing.expectEqualStrings(want, out.items);
}

test "a CR LF split by a read gives one newline with iso8859-1 (io-2)" {
    try expectFault(false,
        \\lassign [chan pipe] a b
        \\fconfigure $a -blocking 0 -encoding iso8859-1
        \\fconfigure $b -translation binary -buffering none
        \\puts -nonewline $b x\r
        \\set r [split [read $a] \n]
        \\puts -nonewline $b \ny
        \\lappend r [split [read $a] \n]
        \\puts $r
    , "x {} y\n");
}

test "a nonblocking crlf read holds a CR whose LF has not come (io-27)" {
    try expectFault(false,
        \\lassign [chan pipe] a b
        \\fconfigure $a -blocking 0 -translation crlf
        \\fconfigure $b -translation binary
        \\puts -nonewline $b x\r
        \\flush $b
        \\set r [list [read $a]]
        \\puts -nonewline $b \ny
        \\flush $b
        \\lappend r [read $a]
        \\puts [string map {\r R \n N} $r]
    , "x {Ny}\n");
}

test "fblocked is 1 after a nonblocking read that took all the data (io-49)" {
    try expectFault(false,
        \\lassign [chan pipe] a b
        \\fconfigure $a -blocking 0
        \\puts -nonewline $b abc
        \\flush $b
        \\read $a
        \\puts [fblocked $a]
    , "1\n");
}

test "a read of a CR LF by count leaves the LF: tell and seek current agree (io-26)" {
    try expectFault(false,
        \\set f [open zz wb]
        \\puts -nonewline $f a\r\nb
        \\close $f
        \\set f [open zz]
        \\read $f 2
        \\puts [tell $f]
        \\seek $f 0 current
        \\puts [string length [read $f]]
    , "2\n2\n");
}

test "chan truncate drops the read-ahead so gets sees the cut file (io-28)" {
    try expectFault(false,
        \\set f [open zz wb]
        \\puts -nonewline $f abc\ndefghi\njkl\n
        \\close $f
        \\set f [open zz r+]
        \\gets $f
        \\chan truncate $f 5
        \\puts [gets $f]
    , "d\n");
}

test "chan copy counts the characters of a text input, not its bytes (io-12)" {
    try expectFault(false,
        \\set f [open a wb]
        \\puts -nonewline $f abc\ndef\r\nghi
        \\close $f
        \\set i [open a]
        \\set o [open b w]
        \\puts [chan copy $i $o]
    , "11\n");
}

test "chan copy at 8.6 writes the UTF-8 bytes of a text to a binary channel (io-13)" {
    try expectFault(false,
        \\set f [open u wb]
        \\puts -nonewline $f \xe3\x81\x82
        \\close $f
        \\set i [open u]
        \\fconfigure $i -encoding utf-8
        \\set o [open b w]
        \\fconfigure $o -translation binary
        \\chan copy $i $o
        \\close $o
        \\set f [open b rb]
        \\puts [binary encode hex [read $f]]
    , "e38182\n");
}

test "chan copy writes the text before an invalid byte at 9.1 (io-14)" {
    try expectFault(true,
        \\set f [open u wb]
        \\puts -nonewline $f ab\xff!
        \\close $f
        \\set i [open u]
        \\fconfigure $i -encoding utf-8
        \\set o [open b w]
        \\catch {chan copy $i $o}
        \\close $o
        \\puts [file size b]
    , "2\n");
}

test "a line end of UTF-16 that comes in two parts ends no program (#2599)" {
    if (tcl.sys.pipe() == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    // The CR is whole, and the LF has only its first byte. Before, the place
    // of the script went past the end of the buffer, and the next read ended
    // with an integer overflow. U+010A has the byte of a LF and is none.
    try std.testing.expectEqualStrings("1 a 1 b 3 \u{10a}cd", try it.str(try it.eval(
        \\lassign [chan pipe] a b
        \\fconfigure $a -blocking 0 -encoding unicode -translation auto
        \\fconfigure $b -translation binary -buffering none
        \\puts -nonewline $b a\0\r\0\n
        \\set r [list [gets $a l] $l]
        \\puts -nonewline $b \0b\0\r\0
        \\lappend r [gets $a l] $l
        \\puts -nonewline $b \n\1c\0d\0\n\0
        \\lappend r [gets $a l] $l
        \\set r
    )));
}

test "a read after a CR LF that the count before it cut has its full length (#2599)" {
    if (tcl.sys.pipe() == null) return error.SkipZigTest;
    // As in tclsh 8.6.16, also for a channel that blocks, and the end of the
    // input comes with the read that takes the last character.
    for ([_][]const u8{ "0", "1" }) |blocking| for ([_][]const u8{ "utf-8", "iso8859-1", "unicode" }) |name| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.channels));
        try it.setTclVersion(.v8_6);
        try it.setVar("blocking", .{ .str = blocking });
        try it.setVar("name", .{ .str = name });
        try std.testing.expectEqualStrings("{OK\n} b ody {} 1", try it.str(try it.eval(
            \\lassign [chan pipe] a b
            \\fconfigure $a -blocking $blocking -encoding $name
            \\fconfigure $b -encoding $name -translation lf
            \\puts -nonewline $b OK\r\nbody
            \\close $b
            \\list [read $a 3] [read $a 1] [read $a 3] [read $a] [eof $a]
        )));
    };
}
