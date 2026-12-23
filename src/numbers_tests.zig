//! Tests of integers and doubles as Tcl reads them: the size of a C int,
//! 64 bits, and `expr` with large values.
//!
//! The scripts with no host part are in tests/unit/expr.tcl. `format` is
//! in format_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const check = testkit.check;
const bgNow = testkit.bgNow;
const bgSleep = testkit.bgSleep;

test "a compare keeps the text of each string that looks like a number" {
    for ([_][]const u8{ "0", "-0", "+1", "007", "0x10", "0b1", " 1", "1 ", "1e3", "1.0", "9223372036854775807", "-9223372036854775808", "9223372036854775808", "-9223372036854775809" }) |text| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        const q = try std.fmt.allocPrint(std.testing.allocator, "proc f {{x}} {{ if {{$x < 5}} {{ set r 1 }} else {{ set r 0 }}; if {{$x == 5}} {{ incr r }}; return [list $x [string length $x] [string is integer -strict $x] [string is wideinteger -strict $x] [catch {{incr x 0}}]] }}; f {{{s}}}", .{text});
        defer std.testing.allocator.free(q);
        const got = try it.str(try it.eval(q));
        var chk: tcl.Interp = undefined;
        try chk.init(std.testing.allocator);
        defer chk.deinit();
        const list = try chk.list(.{ .str = got });
        try std.testing.expectEqualStrings(text, try chk.str(list[0]));
        try std.testing.expectEqual(@as(i64, @intCast(text.len)), try std.fmt.parseInt(i64, try chk.str(list[1]), 10));
    }
}

test "arithmetic keeps the text of each string that looks like a double" {
    // In 9.1, a cell with the canonical text of a double becomes the
    // double on its first use as a number. Each other form stays text,
    // and each form stays text in 8.6, where tcl_precision can change
    // later what a double prints as.
    for ([_]tcl.interp.TclVersion{ .v9_1, .v8_6 }) |ver| {
        for ([_][]const u8{ "2.5", "-0.5", "0.1", "1e+20", "1.0", "100.0", "2.50", "1e3", ".5", "5.", "+2.5", " 2.5", "2.5 ", "1E3", "-0.0", "00.5", "1e20", "0.30000000000000004", "123456789.125" }) |text| {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            try it.setTclVersion(ver);
            const q = try std.fmt.allocPrint(std.testing.allocator, "proc f {{x}} {{ set y 1.5; set r 0.0; for {{set i 0}} {{$i < 3}} {{incr i}} {{ set r [expr {{$x * $y}}] }}; return [list $x [string length $x] [expr {{$r == $x * 1.5}}]] }}; f {{{s}}}", .{text});
            defer std.testing.allocator.free(q);
            const got = try it.str(try it.eval(q));
            var chk: tcl.Interp = undefined;
            try chk.init(std.testing.allocator);
            defer chk.deinit();
            const list = try chk.list(.{ .str = got });
            try std.testing.expectEqualStrings(text, try chk.str(list[0]));
            try std.testing.expectEqual(@as(i64, @intCast(text.len)), try std.fmt.parseInt(i64, try chk.str(list[1]), 10));
            try std.testing.expectEqualStrings("1", try chk.str(list[2]));
        }
    }
    {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v8_6);
        try std.testing.expectEqualStrings("0.1", try it.str(try it.eval("proc f {x} { set y [expr {$x * 2}]; set ::tcl_precision 17; return $x }; f 0.1")));
    }
}

test "a C int of Tcl 9.1 takes the last 2^31 integers below 2^64 (#2599)" {
    const script =
        \\set r {}
        \\foreach v {18446744071562067967 18446744071562067968 18446744073709551615 18446744073709551616 -18446744073709551615} {
        \\    lappend r [catch {format %c $v} m] [scan $m %c]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 105 1 105 1 105 1 105 1 105",
        "1 105 0 65533 0 65533 1 105 1 105",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "lsort, lsearch, and after with integers past 64 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {9223372036854775808 0xffffffffffffffff 18446744073709551615 99999999999999999999} {
        \\    foreach c {{lsort -integer [list 3 $v]} {lsearch -integer -sorted [list 1 3 $v] $v} {lsearch -integer -sorted [list 1 3 $v] 3} {lsearch -integer -sorted -bisect [list 1 3 $v] 5} {after cancel [after $v {}]}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\catch {lsort -integer {1 99999999999999999999}} m
        \\lappend r $m
        \\catch {after 99999999999999999999 {}} m o
        \\lappend r [dict get $o -errorcode]
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "9223372036854775808 3,-1,1,2,,0xffffffffffffffff 3,-1,1,2,,18446744073709551615 3,-1,1,2,,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,integer value too large to represent,TCL LOOKUP INDEX argument 99999999999999999999",
        "IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,LOOKUP,integer value too large to represent,TCL LOOKUP INDEX argument 99999999999999999999",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.hosts.event = .{ .now = bgNow, .sleep = bgSleep };
        try tcl.event.register(&it);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "double() of an integer outside the range of a double is an infinity (#2599)" {
    const script =
        \\set r {}
        \\foreach e {10**400 -(10**400) 2**1024-2**970 2**1024-2**970-1 2**53+1} {
        \\    set v [expr $e]
        \\    lappend r [expr {double($v)}] [tcl::mathfunc::double $v]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "Inf Inf -Inf -Inf Inf Inf 1.7976931348623157e+308 1.7976931348623157e+308 9007199254740992.0 9007199254740992.0",
        "Inf Inf -Inf -Inf Inf Inf 1.7976931348623157e+308 1.7976931348623157e+308 9007199254740992.0 9007199254740992.0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "lsort -real and lsearch -real read an integer of each size and base (#2599)" {
    const script =
        \\list [lsort -real {0x1fffffffffffff80000000 0xfffffffffffffbff 1.0 1e30 -0x1fffffffffffff80000000}] [lsearch -real {1 0xfffffffffffffc00} 0xfffffffffffffc00] [lsearch -real -sorted {1 5.0 0x1fffffffffffff80000000} 0x1fffffffffffff80000000]
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "{-0x1fffffffffffff80000000 1.0 0xfffffffffffffbff 0x1fffffffffffff80000000 1e30} 1 2",
        "{-0x1fffffffffffff80000000 1.0 0xfffffffffffffbff 0x1fffffffffffff80000000 1e30} 1 2",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "an index with a blank next to the sign of its offset is an error (#2599)" {
    const script =
        \\set r {}
        \\foreach i {{1 -1} {1 +1} {1+ 1} {1 + 1} {end- 1} {end+ 1} {1+ +1} "1\t+1" {1+1 } { 1+1} {end-1 } {1 } {1--1}} {
        \\    lappend r [catch {string index abc $i} m] [string range $m 0 2] [catch {lrange {a b c} $i end}] [catch {lindex {{a b c} {a b c}} [list 1 $i]}]
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,0,c,0,0,0,c,0,0,0,b,0,0,0,b,0,0,0,c,0,0",
        "1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,1,bad,1,1,0,c,0,0,0,c,0,0,0,b,0,0,0,b,0,0,0,c,0,0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "the error codes of -index in lsort and lsearch (#2599)" {
    const script =
        \\set r {}
        \\foreach i {-1 end--1} {
        \\    catch {lsort -index $i {{a b} {b a}}} m o; lappend r [dict get $o -errorcode]
        \\    catch {lsearch -index $i {{a b} {b a}} a} m o; lappend r [dict get $o -errorcode] $m
        \\}
        \\catch {lsearch -stride 2 -index {-1 0} {a b c d} a} m o; lappend r [dict get $o -errorcode] $m
        \\catch {lsearch -stride 2 -index {2 0} {a b c d} a} m o; lappend r [dict get $o -errorcode] $m
        \\catch {lsort -stride 2 -index {-1 0} {a b c d}} m o; lappend r [dict get $o -errorcode] $m
        \\catch {lsort -stride 2 -index {2 0} {a b c d}} m o; lappend r [dict get $o -errorcode] $m
        \\join $r |
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "TCL VALUE INDEXOUTOFRANGE|TCL VALUE INDEXOUTOFRANGE|index \"-1\" cannot select an element from any list|TCL VALUE INDEXOUTOFRANGE|TCL VALUE INDEXOUTOFRANGE|index \"end--1\" cannot select an element from any list|TCL LOOKUP INDEX option -stride|bad option \"-stride\": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices|TCL LOOKUP INDEX option -stride|bad option \"-stride\": must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices|TCL VALUE INDEXOUTOFRANGE|index \"-1\" cannot select an element from any list|TCL OPERATION LSORT BADINDEX|when used with \"-stride\", the leading \"-index\" value must be within the group",
        "TCL VALUE INDEX OUTOFRANGE|TCL VALUE INDEX OUTOFRANGE|index \"-1\" out of range|TCL VALUE INDEX OUTOFRANGE|TCL VALUE INDEX OUTOFRANGE|index \"end--1\" out of range|TCL VALUE INDEX OUTOFRANGE|index \"-1\" out of range|TCL OPERATION LSEARCH BADINDEX|when used with \"-stride\", the leading \"-index\" value must be within the group|TCL VALUE INDEX OUTOFRANGE|index \"-1\" out of range|TCL OPERATION LSORT BADINDEX|when used with \"-stride\", the leading \"-index\" value must be within the group",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a hexadecimal integer below -2^63 or in a list is past 64 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {-0xffffffffffffffff -0x8000000000000001 -0x8000000000000000 0x7fffffffffffffff 0x8000000000000000} {
        \\    foreach c {{lsort -integer [list 1 $v]} {lsort -integer [list 1 [list $v]]} {after cancel [after [list $v] {}]}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 -0xffffffffffffffff,1 -0xffffffffffffffff,,1 -0x8000000000000001,1 -0x8000000000000001,,-0x8000000000000000 1,-0x8000000000000000 1,,1 0x7fffffffffffffff,1 0x7fffffffffffffff,,0x8000000000000000 1,0x8000000000000000 1,",
        "IOVERFLOW,IOVERFLOW,LOOKUP,IOVERFLOW,IOVERFLOW,LOOKUP,-0x8000000000000000 1,-0x8000000000000000 1,,1 0x7fffffffffffffff,1 0x7fffffffffffffff,TIME,IOVERFLOW,IOVERFLOW,LOOKUP",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.hosts.event = .{ .now = bgNow, .sleep = bgSleep };
        try tcl.event.register(&it);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a C int of Tcl 8.6 takes no hexadecimal integer past 32 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {0xffffffffffffffff 0xffffffff80000000 0xffffffff7fffffff -0xffffffffffffffff -0xfffffffffffffffe 0x41 -0xffffffbf} {
        \\    lappend r [catch {format %c $v} m] [scan $m %c]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 105 1 105 1 105 1 105 1 105 0 65 0 65",
        "0 65533 0 65533 1 105 1 105 1 105 0 65 1 105",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "zlib crc32 and adler32 read the start as a C int (#2599)" {
    const script =
        \\set r {}
        \\foreach v {0xffffffffffffffff 18446744073709551615 0xffffffff7fffffff 4294967296 4294967295 -4294967295 -1} {
        \\    foreach s {crc32 adler32} {
        \\        if {[catch {zlib $s a $v} m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW 3310005809 8192111 2679148245 6422626 3310005809 8192111",
        "3310005809 8192111 3310005809 8192111 IOVERFLOW IOVERFLOW IOVERFLOW IOVERFLOW 3310005809 8192111 IOVERFLOW IOVERFLOW 3310005809 8192111",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a count takes no hexadecimal integer past 64 bits (#2599)" {
    const script =
        \\interp create k
        \\proc level v {info frame $v}
        \\set r {}
        \\foreach v {0xffffffffffffffff -0xffffffffffffffff 18446744073709551615} {
        \\    foreach c {{string repeat a $v} {string repeat a [list $v]} {lrepeat $v a} {lsort -stride $v {a b}} {time {} $v} {format %*d $v 1} {format %.*d $v 1} {string compare -length $v a b} {info level $v} {binary encode base64 -maxlen $v abc} {binary encode uuencode -maxlen $v abc} {interp recursionlimit k $v} {interp limit k time -granularity $v} {interp limit k command -granularity $v}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\    lappend r [catch {level $v}]
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1",
        "IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,BINARY,IOVERFLOW,OPERATION,OPERATION,0,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,1,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,BINARY,IOVERFLOW,OPERATION,OPERATION,0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a decimal integer from 2^63 to 2^64-1 is its low 64 bits in Tcl 8.6 (#2599)" {
    const script =
        \\set r {}
        \\foreach v {9223372036854775808 18446744073709551615 -18446744073709551615 18446744073709551616} {
        \\    foreach c {{binary encode hex [binary format w $v]} {lsort -integer [list 1 [list $v]]} {zlib compress a $v} {zlib decompress [zlib compress a] $v}} {
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r $m}
        \\    }
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "0000000000000080,9223372036854775808 1,IOVERFLOW,IOVERFLOW,ffffffffffffffff,18446744073709551615 1,IOVERFLOW,IOVERFLOW,0100000000000000,1 -18446744073709551615,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW",
        "0000000000000080,IOVERFLOW,IOVERFLOW,IOVERFLOW,ffffffffffffffff,IOVERFLOW,VALUE,IOVERFLOW,0100000000000000,IOVERFLOW,IOVERFLOW,IOVERFLOW,0000000000000000,IOVERFLOW,IOVERFLOW,IOVERFLOW",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a count of Tcl 8.6 is a C int (#2599)" {
    const script =
        \\set r {}
        \\interp create k
        \\foreach v {4294967296 2147483648 4294967295 -4294967295 -4294967296} {
        \\    foreach c {{string repeat {} $v} {lindex [time {} $v] 1} {string compare -length $v a b} {lsort -stride $v {a b}} {interp limit k command -value $v} {zlib decompress [zlib compress a] $v}} {
        \\        # A count of 2^31 or more runs for a long time in Tcl 9.1.
        \\        if {[info tclversion] eq "9.1" && $v > 0 && [regexp {(time|repeat)} $c]} continue
        \\        if {[catch $c m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {lappend r [string range $m 0 20]}
        \\    }
        \\}
        \\join $r ,
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,,microseconds,-1,OPERATION,OPERATION,VALUE,,microseconds,-1,OPERATION,OPERATION,VALUE,,microseconds,-1,OPERATION,,VALUE,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW,IOVERFLOW",
        "-1,OPERATION,,VALUE,-1,OPERATION,,VALUE,-1,OPERATION,,VALUE,,microseconds,-1,OPERATION,OPERATION,VALUE,,microseconds,-1,OPERATION,OPERATION,VALUE",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "int() keeps the low 64 bits in Tcl 8.6 and each digit in Tcl 9.1 (TIP 514)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "0 5076964154930102272 3 0", "1180591620717411303424 1000000000000000019884624838656 3 0" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("list [expr {int(2**70)}] [expr {int(1e30)}] [expr {int(3.7)}] [expr {wide(2**70)}]")));
    }
}

test "an index keeps 32 bits in Tcl 8.6 and 64 bits in Tcl 9.1 (TIP 616)" {
    // Tcl 8.6 takes an integer of at most 0xFFFFFFFF with its sign and
    // keeps its low 32 bits, so 4294967295 is -1. A larger integer is a
    // bad index. The results are those of tclsh 8.6.16, in a proc too.
    const script = "list [catch {string index abc 4294967296}] [catch {lindex {a b c} 4294967296}] [lindex {a b c} 4294967295+2] [catch {lrange {a b c} 4294967296 end}] [lindex {a b c} -4294967295] [lindex {a b c} 4294967295]";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "1 1 b 1 b {}", "0 0 {} 0 {} {}" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
        const in_proc = try std.fmt.allocPrint(it.alloc(), "proc p {{}} {{{s}}}; p; p", .{script});
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(in_proc)));
        try std.testing.expectEqualStrings("c b", try it.str(try it.eval("list [lindex {a b c} end] [string index abc 1]")));
    }
}

test "the number forms of Tcl 9.1 stay the same with the early end for a text that is no number" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "expr {1_000 + 1}", "1001" },
        .{ "expr {0d10 + 1}", "11" },
        .{ "expr {-1_0 + 1}", "-9" },
        .{ "expr {+0x1_f + 1}", "32" },
        .{ "expr {.5_0 + 1}", "1.5" },
        .{ "expr {\" 1_0 \" + 1}", "11" },
        .{ "expr {-.2_5 * 4}", "-1.0" },
        .{ "expr {0b1_1 + 0o1_7}", "18" },
        .{ "expr {\"-0D1_2\" + 0}", "-12" },
        .{ "expr {\"1_0\" == \"10\"}", "1" },
        // A text that is no number: the compare of strings.
        .{ "expr {\"x1_0\" == \"x10\"}", "0" },
        .{ "expr {\"a_1\" < \"b\"}", "1" },
        .{ "expr {\"_1\" < \"a\"}", "1" },
        .{ "expr {\"abc\" >= \"abd\"}", "0" },
        .{ "set a [string repeat a 1000]x; set b [string repeat a 1000]y; list [expr {$a < $b}] [expr {$a > $b}] [expr {$a <= $a}] [expr {$b >= $a}]", "1 0 1 1" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "floor and ceil of an integer that a double cannot hold (#2586)" {
    try check(&.{
        .{ "expr {ceil(9007199254740993)}", "9007199254740994.0" },
        .{ "expr {floor(9007199254740993)}", "9007199254740992.0" },
        .{ "expr {floor(-9007199254740993)}", "-9007199254740994.0" },
        .{ "expr {ceil(-9007199254740993)}", "-9007199254740992.0" },
        .{ "expr {floor(9223372036854775807)}", "9.223372036854775e+18" },
        .{ "expr {ceil(9223372036854775807)}", "9.223372036854776e+18" },
        .{ "expr {floor(10**30)}", "9.999999999999999e+29" },
        .{ "list [expr {floor(10**320)}] [expr {ceil(10**320)}]", "1.7976931348623157e+308 Inf" },
        .{ "list [expr {floor(-(10**320))}] [expr {ceil(-(10**320))}]", "-Inf -1.7976931348623157e+308" },
        // tclsh 8.6.14 gives 1.844674407370955e+19, which is below 2^64 - 3.
        .{ "expr {ceil(2**64-3)}", "1.8446744073709552e+19" },
        .{ "list [expr {floor(2**80)}] [expr {ceil(2**80)}]", "1.2089258196146292e+24 1.2089258196146292e+24" },
        .{ "list [expr {floor(7)}] [expr {ceil(-7)}] [expr {floor(-2.5)}] [expr {ceil(Inf)}]", "7.0 -7.0 -3.0 Inf" },
    });
}

fn cmdCInt(it: *tcl.Interp, argv: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.interp.Error!tcl.Value {
    return .{ .int = try it.cInt(argv[1]) };
}

test "cInt gives the codes of Tcl_GetIntFromObj of each Tcl release" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("cint", cmdCInt);
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        // The word, Tcl 8.6, Tcl 9.1.
        .{ "12", "0 12", "0 12" },
        .{ "0x10", "0 16", "0 16" },
        .{ "a", "1 {expected integer but got \"a\"} {TCL VALUE INTEGER}", "1 {expected integer but got \"a\"} {TCL VALUE NUMBER}" },
        .{ "1.5", "1 {expected integer but got \"1.5\"} {TCL VALUE INTEGER}", "1 {expected integer but got \"1.5\"} {TCL VALUE NUMBER}" },
        .{ "[expr {1.5}]", "1 {expected integer but got \"1.5\"} {TCL VALUE INTEGER}", "1 {expected integer but got \"1.5\"} {TCL VALUE INTEGER}" },
        .{ "4294967295", "0 -1", "0 -1" },
        .{ "4294967296", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}" },
        .{ "-4294967295", "0 1", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}" },
        .{ "-2147483648", "0 -2147483648", "0 -2147483648" },
        .{ "99999999999999999999", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}", "1 {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}" },
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, 1..) |ver, col| {
        try it.setTclVersion(ver);
        for (cases) |c| {
            var b: [128]u8 = undefined;
            const s = try std.fmt.bufPrint(&b, "list [catch {{cint {s}}} m o] $m {{*}}[expr {{[dict get $o -code] ? [list [dict get $o -errorcode]] : {{}}}}]", .{c[0]});
            const want = if (col == 1) c[1] else c[2];
            const got = try it.str(try it.eval(s));
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} in {t}: {s}\n", .{ c[0], ver, got });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "the core commands that read Tcl_GetIntFromObj give its error codes" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp) | @backingInt(tcl.interp.Capability.clock));
    _ = try it.eval("interp create c");
    const cases = [_]struct { []const u8, []const u8 }{
        // The script, and the code of Tcl 8.6 for its bad integer x. Tcl
        // 9.1 gives TCL VALUE NUMBER for each one.
        .{ "string repeat a x", "TCL VALUE INTEGER" },
        .{ "lrepeat x a", "TCL VALUE INTEGER" },
        .{ "lsort -stride x {a b}", "TCL VALUE INTEGER" },
        .{ "string compare -length x a b", "TCL VALUE INTEGER" },
        .{ "info level x", "TCL VALUE INTEGER" },
        .{ "format %*d x 1", "TCL VALUE INTEGER" },
        .{ "time {} x", "TCL VALUE INTEGER" },
        .{ "interp recursionlimit c x", "TCL VALUE INTEGER" },
        .{ "interp limit c command -value x", "TCL VALUE INTEGER" },
        .{ "interp limit c command -granularity x", "TCL VALUE INTEGER" },
        .{ "interp limit c time -seconds x", "TCL VALUE NUMBER" },
        .{ "string repeat a 99999999999999999999", "ARITH IOVERFLOW {integer value too large to represent}" },
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        try it.setTclVersion(ver);
        for (cases) |c| {
            var b: [160]u8 = undefined;
            const s = try std.fmt.bufPrint(&b, "catch {{{s}}} m o; dict get $o -errorcode", .{c[0]});
            // The big integer is checked in Tcl 8.6 only.
            if (ver == .v9_1 and std.mem.startsWith(u8, c[1], "ARITH")) continue;
            const want = if (ver == .v8_6) c[1] else "TCL VALUE NUMBER";
            const got = try it.str(try it.eval(s));
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} in {t}: {s}\n", .{ c[0], ver, got });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "tcl::unsupported::representation gives the kind of a value with no address (#2437)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const probe =
        \\set r {}
        \\foreach v [list abc [expr {6*7}] [list a b] [string repeat x 20] [binary format a2 ab]] {
        \\    lappend r [lindex [tcl::unsupported::representation $v] 3]
        \\}
        \\lappend r [tcl::unsupported::representation [string repeat é 9]]
        \\lappend r [catch {tcl::unsupported::representation} m] $m
    ;
    try std.testing.expectEqualStrings(
        "pure int list pure bytearray {value is a pure string with a refcount of 1, object pointer at 0x0, string representation \"\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}...\"} 1 {wrong # args: should be \"tcl::unsupported::representation value\"}",
        try it.str(try it.eval(probe)),
    );
    it.tcl = .v9_1;
    try std.testing.expectEqualStrings("value is a double with a refcount of 1, object pointer at 0x0, internal representation 3, no string representation", try it.str(try it.eval("tcl::unsupported::representation [expr {1.5*2}]")));
    it.tcl = .v8_6;
    try std.testing.expectEqualStrings("value is a double with a refcount of 1, object pointer at 0x0, internal representation 0x4008000000000000:(nil), no string representation", try it.str(try it.eval("tcl::unsupported::representation [expr {1.5*2}]")));
}
