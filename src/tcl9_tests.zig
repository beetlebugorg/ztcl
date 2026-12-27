//! Tests of the Tcl release switch (`Interp.tcl`). Each case runs a
//! script in an interpreter that follows Tcl 8.6 and in one that follows
//! Tcl 9.1, and compares each result with the result of tclsh 8.6.16 and
//! tclsh 9.1.0. A result that starts with "!" is an error message.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;

/// One script and the result of each release.
const Case = struct { []const u8, []const u8, []const u8 };

fn run(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |v| return it.str(v) else |e| switch (e) {
        error.TclError => return std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)}),
        else => return e,
    }
}

fn checkOne(v: tcl.interp.TclVersion, caps: u64, script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(caps);
    try it.setTclVersion(v);
    const got = try run(&it, script);
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("Tcl {s}: {s}\nwant: {s}\ngot:  {s}\n", .{ v.version(), script, want, got });
        return error.TestUnexpectedResult;
    }
}

fn check(caps: u64, cases: []const Case) !void {
    for (cases) |c| {
        try checkOne(.v8_6, caps, c[0], c[1]);
        try checkOne(.v9_1, caps, c[0], c[2]);
    }
}

test "a change of the release after a package command retags Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.package));
    try std.testing.expectEqualStrings("8.6.16", try run(&it, "package provide Tcl"));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("9.1.0", try run(&it, "package provide Tcl"));
}

const no86 = "!invalid command name \"";

test "a change of the release adds and removes the commands of 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("lseq", try run(&it, "info commands lseq"));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("", try run(&it, "info commands lseq"));
}

test "a quote, a brace, or a paren in an array index is an error of Tcl 9.1 (ztcl#2383)" {
    try check(0, &.{
        .{ "info complete {word $a(}", "0", "0" },
        .{ "info complete {set x $a(b\"c}", "0", "1" },
        .{ "set a(x\"y) 1; catch {set z $a(x\"y)} m; set m", "1", "invalid character in array index" },
        .{ "set a(x(y) 2; catch {set z $a(x(y)} m; set m", "2", "invalid character in array index" },
        .{ "set a(x\"y) 3; set z $a(x\\\"y)", "3", "3" },
    });
}

test "the encoding tables of the build work with no file (ztcl#1640)" {
    if (comptime !tcl.encdata.on) return error.SkipZigTest;
    const caps = @backingInt(cap.channels);
    try check(caps, &.{
        .{ "info complete {a b \"c $dd(\"}", "0", "1" },
        .{ "binary encode hex [encoding convertto shiftjis \"\\u3042\\u30a2\"]", "82a08341", "82a08341" },
        .{ "binary encode hex [encoding convertto cp1252 \"\\u20ac\"]", "80", "80" },
        .{ "encoding convertfrom koi8-r \\xc1", "\u{430}", "\u{430}" },
        .{ "expr {\"shiftjis\" in [encoding names]}", "1", "1" },
        // cp165 is a table of Tcl 9 only.
        .{ "expr {\"cp165\" in [encoding names]}", "0", "1" },
        .{ "llength [encoding names]", "85", "95" },
    });
}

test "Tcl 9.1 encoding options, profiles, format, and binary (ztcl#2265)" {
    const caps = @backingInt(cap.channels);
    try check(caps, &.{
        .{ "encoding convertto binary abc", "!unknown encoding \"binary\"", "!unknown encoding \"binary\"" },
        .{ "encoding convertfrom -profile tcl8 \"\\x20\"", "!wrong # args: should be \"encoding convertfrom ?encoding? data\"", "!wrong # args: should be \"::tcl::encoding::convertfrom ?-profile profile? ?-failindex var? encoding data\" or \"::tcl::encoding::convertfrom data\"" },
        .{ "encoding convertfrom iso8859-1 utf-8 abc", "!wrong # args: should be \"encoding convertfrom ?encoding? data\"", "!bad option \"iso8859-1\": must be -profile or -failindex" },
        .{ "encoding convertfrom -p replace -f v utf-8 \"A\\xC0\\x80\\xC0\\xA2\"", "!wrong # args: should be \"encoding convertfrom ?encoding? data\"", "A\u{FFFD}\u{FFFD}\u{FFFD}" },
        .{ "encoding convertto -profile strict utf-8 \\uD800", "!wrong # args: should be \"encoding convertto ?encoding? data\"", "!unexpected character at index 0: 'U+00D800'" },
        .{ "encoding convertfrom -profile replace iso2022-jp x\\x1B\\x7Aaby", "!wrong # args: should be \"encoding convertfrom ?encoding? data\"", "x\u{FFFD}y" },
        .{ "format {%#d %#05d %#x} 6 6 6", "6 00006 0x6", "0d6 0d006 0x6" },
        .{ "format %llu 0xabcdef0123456789abcdef", "!unsigned bignum format is invalid", "207698809136909011942886895" },
        .{ "format %p 0x80000000", "!bad field specifier \"p\"", "0x80000000" },
        .{ "binary encode hex [binary format f 3.4028236e38]", "ffff7f7f", "0000807f" },
        .{ "binary scan \\u0141 a* v", "1", "!expected code point values below 0xff but value at byte offset 0 was 0x141" },
        .{ "binary scan abcdef u0a3", "!bad field specifier \"u\"", "!bad field specifier \"u\"" },
    });
}

test "a \\u escape of each surrogate half is one character in 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // 8.6 joins a high half and a low half after it.
    try std.testing.expectEqualStrings("1", try run(&it, "string length \"\\uD83D\\uDE02\""));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("2", try run(&it, "string length \"\\uD83D\\uDE02\""));
    try std.testing.expectEqualStrings("1", try run(&it, "set x \\uD83D; append x \\uDE02; expr {$x eq \"\\uD83D\\uDE02\"}"));
    try std.testing.expectEqualStrings("1", try run(&it, "expr {[string reverse \\uD83D\\uDE02] eq \"\\uDE02\\uD83D\"}"));
    try std.testing.expectEqualStrings("2", try run(&it, "string length [subst {\\uD83D\\uDE02}]"));
}

test "coroinject and coroprobe in 9.1" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("", try run(&it, "info commands coroinject"));
    try it.setTclVersion(.v9_1);
    // The command put in last runs first, with the suspending command and
    // the resume value, and its result goes on.
    try std.testing.expectEqualStrings("{} {} {x y} {yield x B yield x A}", try run(&it,
        \\set ::r {}
        \\coroutine d apply {{} { lmap i {1 2} yield }}
        \\coroinject d apply {{op val} {lappend ::r $op $val A; return $val}}
        \\coroinject d apply {{op val} {lappend ::r $op $val B; return $val}}
        \\list $::r [d x] [d y] $::r
    ));
    try std.testing.expectEqualStrings("1 {} 2 {{a b} {c d}}", try run(&it,
        \\coroutine e apply {{} { lmap i {1 2} {yieldto string cat} }}
        \\list [coroprobe e set i] [e a b] [coroprobe e set i] [e c d]
    ));
    try std.testing.expectEqualStrings("1 {} 2", try run(&it,
        \\coroutine f apply {{} { foreach i {1 2} yield }}
        \\list [catch {coroprobe f set}] [f] [coroprobe f set i]
    ));
}

test "const makes a constant in 9.1 mode, and 8.6 mode has no const" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const rows = [_][2][]const u8{
        .{ "const X 1; list [const X 2] $X", "{} 1" },
        .{ "list [catch {set X 5} m] $m", "1 {can't set \"X\": variable is a constant}" },
        .{ "list [catch {incr X} m] $m", "1 {can't incr \"X\": variable is a constant}" },
        .{ "list [catch {append X a} m] $m", "1 {can't set \"X\": variable is a constant}" },
        .{ "list [catch {unset X} m] $m", "1 {can't unset \"X\": variable is a constant}" },
        .{ "unset -nocomplain X; set X", "1" },
        .{ "proc p {} { upvar 0 ::X y; set y 2 }; list [catch p m] $m", "1 {can't set \"y\": variable is a constant}" },
        .{ "proc q {} { const L 3; catch {set L 4}; set L }; list [q] [q]", "3 3" },
        .{ "array set A {a 1}; list [catch {const A 1} m] $m", "1 {can't make constant \"A\": variable is array}" },
        .{ "list [catch {const A(a) 1} m] $m", "1 {can't make constant \"A(a)\": name refers to an element in an array}" },
        .{ "list [catch {const ::nons::x 1} m] $m", "1 {can't const \"::nons::x\": parent namespace doesn't exist}" },
        .{ "list [catch {const} m] $m", "1 {wrong # args: should be \"const varName value\"}" },
        .{ "set V 1; list [info constant X] [info constant V] [info constant nope] [info consts]", "1 0 0 X" },
        .{ "namespace eval n { const K 5 }; list [info consts n::*] [namespace delete n] [info exists n::K]", "::n::K {} 0" },
        // A write trace that fails leaves no constant.
        .{ "trace add variable T write {apply {args {error no}}}; catch {const T 1}; info constant T", "0" },
    };
    for (rows) |r| try std.testing.expectEqualStrings(r[1], try run(&it, r[0]));
    // A compact keeps the constant.
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("1 1 {can't set \"X\": variable is a constant}", try run(&it, "list $X [catch {set X 5} m] $m"));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("1 {invalid command name \"const\"}", try run(&it, "list [catch {const Y 1} m] $m"));
    try std.testing.expectEqualStrings("1", try run(&it, "catch {info consts}"));
}

test "a write trace that unsets the variable empties the result of each writer" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // tclsh 8.6.16 gives these results for these (TclPtrSetVarIdx).
    const rows = [_][2][]const u8{
        .{ "trace add variable x write {apply {args {uplevel #0 unset x}}}; list [set x 5] [info exists x]", "{} 0" },
        .{ "trace add variable y write {apply {args {uplevel #0 unset y}}}; list [lappend y 1] [append y 1] [incr y]", "{} 1 2" },
        .{ "proc p {} {global z; trace add variable z write {apply {args {uplevel #0 unset z}}}; list [set z 5] [append z 1]}; p", "{} 1" },
        // A write trace that changes the value gives the changed value.
        .{ "trace add variable c write {apply {args {uplevel #0 set c 99}}}; list [append c 1] [lappend d 1]", "99 1" },
        .{ "set b(1) 0; trace add variable b write {apply {args {uplevel #0 unset b(1)}}}; list [set b(1) 7] [array size b]", "{} 0" },
    };
    for (rows) |r| try std.testing.expectEqualStrings(r[1], try run(&it, r[0]));
}

test "info vars in namespace eval lists only the namespace in 9.1 (testutils.tcl of Tk 9.1)" {
    // tclsh 8.6.16 adds the global variables; tclsh 9.1.0 does not.
    try check(0, &.{
        .{ "set g 1; namespace eval v { variable x 1; variable y }; namespace eval v { lsort [info vars {[gxy]}] }", "g x y", "x y" },
        .{ "set g 1; namespace eval v { variable x 1 }; namespace eval v { info vars g* }", "g", "" },
        .{ "set g 1; namespace eval v { variable x 1 }; namespace eval v { info vars ::g* }", "::g", "::g" },
    });
}

test "info cmdtype gives zlibStream for a zlib stream (ztcl#2383)" {
    if (comptime !@import("features.zig").on("zlib")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("zlibStream", try run(&it, "set s [zlib stream gzip]; set t [info cmdtype $s]; $s close; set t"));
}

test "namespace delete: a delete trace finds a command of the namespace by a path, then the path drops it (ztcl#2383)" {
    const script =
        \\set ::res {}
        \\namespace eval ns2 {proc p1 caller {lappend ::res $caller}}
        \\namespace eval ns2a {namespace path ::ns2; proc t1 {old new op} {[namespace tail $old] t2}}
        \\trace add command ns2::p1 delete ns2a::t1
        \\namespace delete ns2
        \\list $::res [namespace eval ns2a {namespace path}]
    ;
    try check(0, &.{.{ script, "t2 {}", "t2 {}" }});
}

test "error: an error msg info after a caught error at the global level has the line of its own error (ztcl#2383)" {
    // A `catch` at the global level, then an `error msg info` in a body
    // of package require, uplevel #0, and eval.
    const script =
        \\uplevel #0 {
        \\
        \\    catch {error first}
        \\}
        \\set r {}
        \\package ifneeded t 2.1 {package provide t 2.1; foreach x 1 {error E EI}}
        \\catch {package require t 2.1}
        \\lappend r [lindex [split $::errorInfo "\n"] 1]
        \\catch {uplevel #0 {foreach x 1 {error E EI}}}
        \\lappend r [lindex [split $::errorInfo "\n"] 1]
        \\catch {eval {foreach x 1 {error E EI}}}
        \\lappend r [lindex [split $::errorInfo "\n"] 1]
    ;
    const want = "{    (\"foreach\" body line 1)} {    (\"foreach\" body line 1)} {    (\"foreach\" body line 1)}";
    try check(@backingInt(cap.package), &.{.{ script, want, want }});
}

test "a long series of lseq makes no list for llength, lindex, lrange, and lreverse (ztcl#2519)" {
    const cases = [_][2][]const u8{
        .{ "llength [lseq 0x7fffffffffffffff]", "9223372036854775807" },
        .{ "lindex [lseq 0x7fffffffffffffff] end", "9223372036854775806" },
        .{ "lindex [lseq 0x7fffffff] 0x80000000", "" },
        .{ "llength [lseq 0x100000000]", "4294967296" },
        .{ "llength [lseq 0 count 16777217]", "16777217" },
        .{ "lindex [lrange [lseq 10 9223372036854775000] 5 end] end-1", "9223372036854774999" },
        .{ "lindex [lreverse [lseq 0.5 to 2000 by 0.25]] 1", "1999.75" },
        .{ "lrange [lreverse [lseq 5000]] 0 2", "4999 4998 4997" },
        .{ "expr {[lrange [lseq 5000] 7 7] + 1}", "8" },
        .{ "string range [lseq 2000] 0 9", "0 1 2 3 4 " },
        .{ "tcl::unsupported::representation [lseq 2000]", "value is a arithseries with a refcount of 1, object pointer at 0x0, internal representation 0x0:0x0, no string representation" },
        .{ "catch {lsort [lseq 0x100000000]} m; set m", "max length of a Tcl list exceeded" },
        .{ "set s [lseq 3000]; set t 0; foreach x $s {incr t $x}; foreach x $s {incr t $x}; set t", "8997000" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        const before = it.counter.used;
        try std.testing.expectEqualStrings(c[1], try run(&it, c[0]));
        // Each case makes at most a list of a few thousand items.
        try std.testing.expect(it.counter.used - before < 1 << 20);
    }
}

test "lsearch: an empty list for -index is no -index (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const r = try run(&it,
        \\set out {}
        \\foreach s {
        \\    {-stride 2 -index {} {a b} a}
        \\    {-stride 2 -index {} {a b} b}
        \\    {-stride 2 -index {} {} a}
        \\    {-stride 2 -index {} -all -inline {a b a c} a}
        \\    {-stride 2 -index {} -bisect {a b c d} cc}
        \\    {-stride 2 -index 1 -index {} -exact {a b c d} c}
        \\    {-stride 2 -index {} {a b c} a}
        \\    {-index {} {a b} b}
        \\    {-index {} -subindices {a b} b}
        \\} {catch {lsearch {*}$s} m; lappend out $m}
        \\join $out \n
    );
    try std.testing.expectEqualStrings(
        \\0
        \\-1
        \\-1
        \\a b a c
        \\2
        \\2
        \\list size must be a multiple of the stride length
        \\1
        \\-subindices cannot be used without -index option
    , r);
}

test "scan skips the white space of Unicode (ztcl#2599)" {
    try check(0, &.{
        .{ "scan \\u00a05 %d", "5", "5" },
        .{ "scan \\u30005 %d", "5", "5" },
        .{ "scan a\\u3000b {%s %s}", "a b", "a b" },
        .{ "scan 1\\u20032 1\\u00a0%d", "2", "2" },
        .{ "scan \\u3000 %d v", "-1", "-1" },
        .{ "scan \\u00e95 \\u00e9%d", "5", "5" },
    });
}

test "the set of scan %[...] has characters and the ranges of Tcl (ztcl#2599)" {
    try check(0, &.{
        .{ "scan \\u00e9\\u00ea\\u00f0 %\\[\\u00e8-\\u00eb\\]", "\u{e9}\u{ea}", "\u{e9}\u{ea}" },
        .{ "scan \\u00e9 %\\[\\u00c3\\]", "{}", "{}" },
        .{ "scan \\u65e5\\u672c %\\[\\u65e5\\]", "\u{65e5}", "\u{65e5}" },
        .{ "scan \\u00e9\\u00ea %\\[^\\u00ea\\]", "\u{e9}", "\u{e9}" },
        .{ "scan \\u00e9\\u00eax %1\\[^a\\]%s", "\u{e9} \u{ea}x", "\u{e9} \u{ea}x" },
        .{ "scan d {%[a-c-e]}", "d", "d" },
        .{ "scan - {%[a-c-e]}", "{}", "{}" },
        .{ "scan +x {%[+--]%s}", "{} {}", "{} {}" },
        .{ "scan \\]_-b {%[]-a]%s}", "\\]_ -b", "\\]_ -b" },
        .{ "scan a-c {%[-a]}", "a-", "a-" },
        .{ "catch {scan a {%[a-}} m; set m", "unmatched [ in format string", "unmatched [ in format string" },
    });
}

test "scan gives the nearest integer for a value out of the range in Tcl 9.1 (ztcl#2599)" {
    try check(0, &.{
        .{ "scan -2147483649 %d", "-2147483649", "-2147483648" },
        .{ "scan -4294967295 %d", "-4294967295", "-2147483648" },
        .{ "scan 4294967295 %d", "4294967295", "-1" },
        .{ "scan 4294967296 %d", "4294967296", "2147483647" },
        .{ "scan 9223372036854775808 %ld", "-9223372036854775808", "9223372036854775807" },
        .{ "scan -9223372036854775809 %ld", "9223372036854775807", "-9223372036854775808" },
        .{ "scan ffffffffffffffff %lx", "-1", "9223372036854775807" },
        .{ "scan ffffffffffffffff %x", "-1", "-1" },
        .{ "scan 18446744073709551615 %lu", "18446744073709551615", "9223372036854775807" },
        .{ "scan -1 %u", "18446744073709551615", "18446744073709551615" },
        .{ "scan 2147483648 %u", "2147483648", "18446744071562067968" },
        .{ "scan -20000000000000000000 %lu", "9223372036854775808", "9223372036854775808" },
        .{ "scan -20000000000000000000 %lld", "-20000000000000000000", "-20000000000000000000" },
    });
}

test "scan gives an underflow where the text of a number ends (ztcl#2599)" {
    try check(0, &.{
        .{ "scan . %f", "", "" },
        .{ "scan +7 %1i v", "-1", "-1" },
        .{ "scan + %20X v", "0", "0" },
        .{ "scan + %X v", "-1", "-1" },
        .{ "scan a {%*3s%i%n}", "{} {}", "{} {}" },
        .{ "scan 1.5 {%*3s %X}", "{}", "{}" },
        .{ "scan na %f v", "-1", "-1" },
        .{ "scan in1 %f v", "0", "0" },
        .{ "scan e5 %f v", "0", "0" },
        .{ "scan -. %2f v", "-1", "-1" },
        .{ "scan {nan 5} {%*f %d}", "5", "5" },
        .{ "scan nan %f", "{}", "{}" },
    });
}

test "scan reads a prefix with no digit as the digit 0 (ztcl#2599)" {
    try check(0, &.{
        .{ "scan 0x %x", "0", "0" },
        .{ "scan 0xg %x%s", "0 xg", "0 xg" },
        .{ "scan -0xg %i%s", "0 xg", "0 xg" },
        .{ "scan 0b2 %b%s", "0 b2", "0 b2" },
        .{ "scan 0x1 %2x%s", "0 x1", "0 x1" },
    });
}

test "scan %f reads -0 as an integer (ztcl#2599)" {
    try check(0, &.{
        .{ "scan -0 %f", "0.0", "0.0" },
        .{ "scan -00 %f", "0.0", "0.0" },
        .{ "scan -0. %f", "-0.0", "-0.0" },
        .{ "scan -0e5 %f", "-0.0", "-0.0" },
    });
}

test "scan reads one size, and only h for %c, %s, %n, and %[ (ztcl#2599)" {
    try check(0, &.{
        .{ "catch {scan 300 %hhd} m; set m", "bad scan conversion character \"h\"", "bad scan conversion character \"h\"" },
        .{ "catch {scan 12 %llld} m; set m", "bad scan conversion character \"l\"", "bad scan conversion character \"l\"" },
        .{ "catch {scan 12 %hld} m; set m", "bad scan conversion character \"l\"", "bad scan conversion character \"l\"" },
        .{ "catch {scan 12 %ls} m; set m", "field size modifier may not be specified in %s conversion", "field size modifier may not be specified in %s conversion" },
        .{ "catch {scan 12 %lc} m; set m", "field size modifier may not be specified in %c conversion", "field size modifier may not be specified in %c conversion" },
        .{ "catch {scan 12 %Ln} m; set m", "field size modifier may not be specified in %n conversion", "field size modifier may not be specified in %n conversion" },
        .{ "catch {scan 12 %l\\[1\\]} m; set m", "field size modifier may not be specified in %[ conversion", "field size modifier may not be specified in %[ conversion" },
        .{ "catch {scan ab %0c} m; set m", "field width may not be specified in %c conversion", "field width may not be specified in %c conversion" },
        .{ "scan 12 %hs%hn", "12 2", "12 2" },
        .{ "scan 12 %hc", "49", "49" },
    });
}

test "the errors of scan have the order and the codes of Tcl (ztcl#2599)" {
    try check(0, &.{
        .{ "catch {scan 7 %y} m o; dict get $o -errorcode", "TCL FORMAT BADTYPE", "TCL FORMAT BADTYPE" },
        .{ "catch {scan 7 {%1$d %1$d}} m o; dict get $o -errorcode", "TCL FORMAT POLYASSIGNED", "TCL FORMAT POLYASSIGNED" },
        .{ "catch {scan 7 {%1$d %1$y}} m; set m", "bad scan conversion character \"y\"", "bad scan conversion character \"y\"" },
        .{ "catch {scan 7 {%d %3c} v} m o; list $m [dict get $o -errorcode]", "{different numbers of variable names and field specifiers} {TCL FORMAT FIELDVARMISMATCH}", "{different numbers of variable names and field specifiers} {TCL FORMAT FIELDVARMISMATCH}" },
        .{ "catch {scan 7 %d v w} m o; dict get $o -errorcode", "TCL FORMAT UNASSIGNED", "TCL FORMAT UNASSIGNED" },
        .{ "catch {scan 7 {%d %2$d}} m o; dict get $o -errorcode", "TCL FORMAT MIXEDSPECTYPES", "TCL FORMAT MIXEDSPECTYPES" },
        .{ "catch {scan 7 {%0$d}} m o; dict get $o -errorcode", "TCL FORMAT INDEXRANGE", "TCL FORMAT INDEXRANGE" },
        .{ "catch {scan 7 %3c} m o; dict get $o -errorcode", "TCL FORMAT BADWIDTH", "TCL FORMAT BADWIDTH" },
        .{ "catch {scan 7 %ls} m o; dict get $o -errorcode", "TCL FORMAT BADSIZE", "TCL FORMAT BADSIZE" },
        .{ "catch {scan 7 {%[a}} m o; dict get $o -errorcode", "TCL FORMAT BRACKET", "TCL FORMAT BRACKET" },
        .{ "catch {scan -7 {%llu %y}} m o; dict get $o -errorcode", "TCL FORMAT BADUNSIGNED", "TCL FORMAT BADTYPE" },
        .{ "catch {scan -7 %*llu} m; set m", "unsigned bignum scans are invalid", "" },
        .{ "catch {scan 7 %l} m; string length $m", "33", "33" },
    });
}

test "a backslash in a bracket of a glob pattern is a plain character (ztcl#2599)" {
    try check(0, &.{
        .{ "string match {[a\\]]} a", "0", "0" },
        .{ "string match {[a\\]]} {a]}", "1", "1" },
        .{ "string match {[a\\b]} \\\\", "1", "1" },
        .{ "string match {[\\a-c]} \\\\", "1", "1" },
        .{ "lsearch -glob {a b} {[a\\]]}", "-1", "-1" },
        .{ "switch -glob -- a {{[a\\]]} {set r 1} default {set r 0}}", "0", "0" },
        .{ "string match {\\[a]} {[a]}", "1", "1" },
    });
}

test "the first ] after a hit closes a bracket of a glob pattern (ztcl#2599)" {
    try check(0, &.{
        .{ "string match {[ab-]]} a", "0", "0" },
        .{ "string match {[ab-]]} {a]}", "1", "1" },
        .{ "string match {[b-]]} a", "1", "1" },
        .{ "string match {[ab-} a", "1", "1" },
    });
}

test "binary encode and decode do not cut a character above U+00FF (ztcl#2599)" {
    try check(0, &.{
        .{ "catch {binary encode hex a\\u0100} m; set m", "6100", "expected code point values below 0xff but value at byte offset 1 was 0x100" },
        .{ "catch {binary encode base64 \\u0100} m; set m", "AA==", "expected code point values below 0xff but value at byte offset 0 was 0x100" },
        .{ "catch {binary decode hex \\u0141\\u0141} m; set m", "invalid hexadecimal digit \"\u{141}\" at position 0", "invalid hexadecimal digit \"\u{141}\" (U+000141) at position 0" },
        .{ "catch {binary decode hex -strict ab\\u3000} m; set m", "invalid hexadecimal digit \"\u{3000}\" at position 2", "invalid hexadecimal digit \"\u{3000}\" (U+003000) at position 2" },
        .{ "binary decode base64 \\u0141\\u0141YWJj", "abc", "abc" },
        .{ "catch {binary decode base64 -strict YW\\u0141Jj} m; set m", "invalid base64 character \"\u{141}\" at position 2", "invalid base64 character \"\u{141}\" (U+000141) at position 2" },
        .{ "binary decode uuencode #8\\u01416)C", "abc", "abc" },
        .{ "catch {binary decode uuencode \\u0141} m; set m", "invalid uuencode character \"\u{141}\" at position 0", "invalid uuencode character \"\u{141}\" (U+000141) at position 0" },
    });
}

test "binary encode uuencode checks its -wrapchar (ztcl#2599)" {
    try check(0, &.{
        .{ "catch {binary encode uuencode -wrapchar xy abc} m o; list $m [dict get $o -errorcode]", "{invalid wrapchar; will defeat decoding} {TCL BINARY ENCODE WRAPCHAR}", "{invalid wrapchar; will defeat decoding} {TCL BINARY ENCODE WRAPCHAR}" },
        .{ "catch {binary encode uuencode -wrapchar { } abc} m; set m", "invalid wrapchar; will defeat decoding", "invalid wrapchar; will defeat decoding" },
        .{ "catch {binary encode uuencode -wrapchar x -maxlen 3 abc} m; set m", "invalid wrapchar; will defeat decoding", "invalid wrapchar; will defeat decoding" },
        .{ "binary encode uuencode -wrapchar \\r\\n abc", "#86)C\r\n", "#86)C\r\n" },
        .{ "binary encode uuencode -wrapchar {} abc", "#86)C", "#86)C" },
        .{ "binary encode uuencode -wrapchar \\nx abc", "#86)C\nx", "#86)C\nx" },
        .{ "string length [binary encode uuencode -wrapchar \\n\\u0141 abc]", "8", "8" },
    });
}

test "string toupper with one index before the start changes the first character (ztcl#2599)" {
    try check(0, &.{
        .{ "string toupper abc -1", "Abc", "Abc" },
        .{ "string toupper abc end-10", "Abc", "Abc" },
        .{ "string tolower ABC -1", "aBC", "aBC" },
        .{ "string totitle \\u00e9bc -1", "\u{c9}bc", "\u{c9}bc" },
        .{ "string toupper abc -3 -1", "abc", "abc" },
        .{ "string toupper {} -1", "", "" },
    });
}

test "string is dict -failindex counts each character one time (ztcl#2599)" {
    try check(0, &.{
        .{ "catch {string is dict -failindex i \"\\u00e9 b {a}b\"; set i} m; set m", "bad class \"dict\": must be alnum, alpha, ascii, control, boolean, digit, double, entier, false, graph, integer, list, lower, print, punct, space, true, upper, wideinteger, wordchar, or xdigit", "4" },
        .{ "catch {string is dict -failindex i \"\\u65e5  \\{\"; set i} m; set m", "bad class \"dict\": must be alnum, alpha, ascii, control, boolean, digit, double, entier, false, graph, integer, list, lower, print, punct, space, true, upper, wideinteger, wordchar, or xdigit", "3" },
    });
}

test "string is -failindex reads the number forms of Tcl 9.1 (ztcl#2599)" {
    try check(0, &.{
        .{ "string is integer -failindex i {08 x}; set i", "1", "3" },
        .{ "string is entier -failindex i 1_000x; set i", "1", "5" },
        .{ "string is double -failindex i 08x; set i", "1", "2" },
        .{ "string is entier -failindex i 0d12x; set i", "1", "4" },
        .{ "string is double -failindex i 1_0.2_5x; set i", "1", "7" },
        .{ "string is double -failindex i 0o7_7x; set i", "3", "5" },
        .{ "string is double 0x1_f", "0", "1" },
        .{ "string is double 0b1_01", "0", "1" },
        .{ "string is double 08", "0", "1" },
        .{ "string is double 1_0.5", "0", "1" },
        .{ "string is double 1._5", "0", "0" },
    });
}

test "the digits of NaN(HEX) have no _ (ztcl#2599)" {
    try check(0, &.{
        .{ "string is double NaN(1_2)", "0", "0" },
        .{ "string is double NaN(12)", "1", "1" },
        .{ "catch {expr {double(\"NaN(1_2)\")}}", "1", "1" },
    });
}

test "string first, last, and range give the error of a bad index (ztcl#2599)" {
    try check(0, &.{
        .{ "catch {string first {} abc x} m; set m", "bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?", "bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "catch {string last {} abc x} m; set m", "bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?", "bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "string first {} abc 1", "-1", "-1" },
        .{ "catch {string range abc end+1 x} m; set m", "", "bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "catch {string range abc end+2 x} m; set m", "", "" },
    });
}

test "info level 0 of a coroutine shows the word as written (ztcl#2599)" {
    try check(0, &.{
        .{ "proc g {} {info level 0}; coroutine c g", "g", "g" },
        .{ "namespace eval ns {proc h {} {info level 0}}; coroutine c ns::h", "ns::h", "ns::h" },
        .{ "namespace eval ns {proc h {} {info level 0}; coroutine c h}", "h", "h" },
        .{ "namespace eval ns {proc h {} {info level 0}}; coroutine c ::ns::h", "::ns::h", "::ns::h" },
    });
}
