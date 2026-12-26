//! Tests of the string commands: `subst`, `string`, `regexp`, `regsub`,
//! and the offsets of characters.
//!
//! The scripts with no host part are in tests/unit/strings.tcl. The
//! engine of the regular expressions has regex_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const check = testkit.check;
const evalStr = testkit.evalStr;

test "subst: a break, continue, or return in the index of a variable" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "subst {foo $var([return {x}]) bar}", "foo x bar" },
        .{ "subst {foo $var([break]) bar}", "foo " },
        .{ "subst {foo $var([continue]) bar}", "foo  bar" },
        .{ "proc p {} {subst {foo $var([return {x}]) bar}}; p", "foo x bar" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "subst has the options that turn a substitution on in Tcl 9.1 only (TIP 712)" {
    const script =
        \\set x 123
        \\set r {}
        \\foreach o {-backslashes -commands -variables {-commands -variables} {-ba -co -va} {-backslashes -novariables} -no -bogus -nocommands} {
        \\    catch {subst {*}$o {$x [expr {1 + 2}] \x41}} m
        \\    lappend r $m
        \\}
        \\catch {subst} m
        \\lappend r $m
        \\join $r |
    ;
    const want = [_][]const u8{
        "bad option \"-backslashes\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-commands\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-variables\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-commands\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-ba\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-backslashes\": must be -nobackslashes, -nocommands, or -novariables|ambiguous option \"-no\": must be -nobackslashes, -nocommands, or -novariables|bad option \"-bogus\": must be -nobackslashes, -nocommands, or -novariables|123 [expr {1 + 2}] A|wrong # args: should be \"subst ?-nobackslashes? ?-nocommands? ?-novariables? string\"",
        "$x [expr {1 + 2}] A|$x 3 \\x41|123 [expr {1 + 2}] \\x41|123 3 \\x41|123 3 A|cannot combine positive and negative options|ambiguous option \"-no\": must be -backslashes, -commands, -variables, -nobackslashes, -nocommands, or -novariables|bad option \"-bogus\": must be -backslashes, -commands, -variables, -nobackslashes, -nocommands, or -novariables|123 [expr {1 + 2}] A|wrong # args: should be \"subst ?-backslashes? ?-commands? ?-variables? ?-nobackslashes? ?-nocommands? ?-novariables? string\"",
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, want) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "regsub -command runs a command prefix for each match in Tcl 9.1 only (TIP 463)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {regsub -command {.x.} abcxdefxghi {string length}}
        \\    {regsub -command -all {(.)(.)} abcdef {list ,}}
        \\    {set n 0; regsub -all -command {(?=.)} abcde {apply {args {incr ::n}}}}
        \\    {regsub -all -command {\d+} {1 22 333} {apply {d {expr {$d * 2}}}} v; list $v}
        \\    {regsub -command {(b)|(c)} xcx list}
        \\    {regsub -command {.x.} abcxdef error}
        \\    {regsub -command . abc {}}
        \\    {regsub -command . abc "def \{ghi"}
        \\    {set s {list (.+)}; regsub -command $s {list list} $s}
        \\    {regsub -gorp a b c}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const bad = "bad option \"-command\": must be -all, -nocase, -expanded, -line, -linestop, -lineanchor, -start, or --";
    const b3 = bad ++ "|" ++ bad ++ "|" ++ bad ++ "|";
    const old = b3 ++ b3 ++ b3 ++ "bad option \"-gorp\": must be -all, -nocase, -expanded, -line, -linestop, -lineanchor, -start, or --";
    const new = "ab3efxghi|, ab a b, cd c d, ef e f|1a2b3c4d5e|{2 44 666}|xc {} cx|cxd|command prefix must be a list of at least one element|unmatched open brace in list|(.+) {list list} list|bad option \"-gorp\": must be -all, -command, -expanded, -line, -linestop, -lineanchor, -nocase, -start, or --";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ old, new }) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "the word break commands take a start at the edge of 64 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The `ztcl` program follows Tcl 9.1, where the start is a 64-bit integer.
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        // The two commands of the issue: an overflow with safety checks.
        .{ "tcl_wordBreakAfter {ab cd} 9223372036854775807", "-1" },
        .{ "tcl_startOfPreviousWord {ab cd} -9223372036854775808", "-1" },
        // Each command at both edges.
        .{ "tcl_wordBreakAfter {ab cd} -9223372036854775808", "2" },
        .{ "tcl_wordBreakBefore {ab cd} 9223372036854775807", "3" },
        .{ "tcl_wordBreakBefore {ab cd} -9223372036854775808", "-1" },
        .{ "tcl_endOfWord {ab cd} 9223372036854775807", "-1" },
        .{ "tcl_endOfWord {ab cd} -9223372036854775808", "2" },
        .{ "tcl_startOfNextWord {ab cd} 9223372036854775807", "-1" },
        .{ "tcl_startOfNextWord {ab cd} -9223372036854775808", "3" },
        .{ "tcl_startOfPreviousWord {ab cd} 9223372036854775807", "3" },
        // A start inside the text.
        .{ "tcl_wordBreakAfter {ab cd} 0", "2" },
        .{ "tcl_startOfPreviousWord {ab cd} 4", "3" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "string compare skips a common start and keeps the order of code points" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "string compare [string repeat a 1000]x [string repeat a 1000]y", "-1" },
        .{ "string compare [string repeat a 1000]y [string repeat a 1000]x", "1" },
        .{ "string compare [string repeat a 1000] [string repeat a 1000]", "0" },
        .{ "string compare [string repeat a 1000] [string repeat a 1000]b", "-1" },
        .{ "string compare [string repeat a 1000]b [string repeat a 1000]", "1" },
        // The difference is in the second or third byte of a character.
        .{ "string compare ab\\u00e9 ab\\u00e8", "1" },
        .{ "string compare ab\\u00e8 ab\\u00e9", "-1" },
        .{ "string compare \\u20ac\\u20ac \\u20ac\\u20ad", "-1" },
        .{ "string compare \\u20ac\\u2100 \\u20ac\\u20ff", "1" },
        .{ "string compare \\u00e9 \\u00e9x", "-1" },
        .{ "string compare \\u00e9z \\u20ac", "-1" },
        // -length counts characters, also after characters of 2 bytes.
        .{ "string compare -length 1000 [string repeat a 1000]x [string repeat a 1000]y", "0" },
        .{ "string compare -length 1001 [string repeat a 1000]x [string repeat a 1000]y", "-1" },
        .{ "string compare -length 3 \\u00e9\\u00e9\\u00e9a \\u00e9\\u00e9\\u00e9b", "0" },
        .{ "string compare -length 4 \\u00e9\\u00e9\\u00e9a \\u00e9\\u00e9\\u00e9b", "-1" },
        .{ "string compare -length 2 a\\u00e9x a\\u00e9y", "0" },
        .{ "string compare -length 0 a b", "0" },
        // -nocase with a common start, and with a difference of case in it.
        .{ "string compare -nocase [string repeat a 100]X [string repeat a 100]x", "0" },
        .{ "string compare -nocase [string repeat A 100]x [string repeat a 100]Y", "-1" },
        .{ "string compare -nocase -length 3 \\u00c9\\u00e9ab \\u00e9\\u00c9Ac", "0" },
        .{ "string compare -nocase ab\\u00c9z ab\\u00e9Y", "1" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "byteAt and charAt give the offsets of byteOf and charCount from each last place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cmds = @import("cmds.zig");
    // A long string with characters of 1 to 4 bytes, in the heap of the
    // interpreter, so the last place of an index is kept.
    const units = [_][]const u8{ "a", "b", " ", "\n", "\u{e9}", "\u{f6}", "\u{65e5}", "\u{20ac}", "\u{1F600}", "z" };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(std.testing.allocator);
    var seed: u32 = 12345;
    for (0..6000) |_| {
        seed = seed *% 1103515245 +% 12345;
        try text.appendSlice(std.testing.allocator, units[(seed >> 8) % units.len]);
    }
    const s = try it.alloc().dupe(u8, text.items);
    const n = cmds.charCountOf(&it, s);
    try std.testing.expect(n < s.len);
    // Random indexes, then a walk up and a walk down: each result is the
    // result of the scan from the start.
    for (0..4000) |i| {
        seed = seed *% 1103515245 +% 12345;
        const k: usize = switch (i % 4) {
            0 => (seed >> 4) % (n + 3),
            1 => i,
            2 => n -| i,
            else => (seed >> 4) % 64,
        };
        const want = cmds.byteOf(s, n, k);
        try std.testing.expectEqual(want, cmds.byteAt(&it, s, n, k));
        if (want < s.len) try std.testing.expectEqual(k, cmds.charAt(&it, s, n, want));
    }
    try std.testing.expectEqual(n, cmds.charAt(&it, s, n, s.len));
    // The place of a string stays its own: a second string between the calls.
    const other = try it.alloc().dupe(u8, text.items[0 .. text.items.len / 2]);
    const on = cmds.charCountOf(&it, other);
    try std.testing.expectEqual(cmds.byteOf(other, on, 700), cmds.byteAt(&it, other, on, 700));
    try std.testing.expectEqual(cmds.byteOf(s, n, 701), cmds.byteAt(&it, s, n, 701));
    // A string that starts inside a character has the offsets of byteOf.
    const cut = try it.alloc().dupe(u8, text.items[1..]);
    var odd = try it.alloc().alloc(u8, 400);
    @memset(odd, 0xA9);
    @memcpy(odd[10..300], cut[0..290]);
    const cn = cmds.charCount(odd);
    for ([_]usize{ 0, 1, 5, 100, 250 }) |k| try std.testing.expectEqual(cmds.byteOf(odd, cn, k), cmds.byteAt(&it, odd, cn, k));
    // The script level: the same results before and after a collection.
    const script =
        \\set s [string repeat "ab\u00e9d \u65e5\u672c\n" 500]
        \\set r {}
        \\foreach k {0 1 7 8 2000 3999 4000 1234 12 3998} {lappend r [string index $s $k] [string range $s $k [expr {$k + 2}]] [string first \u65e5 $s $k]}
        \\set r
    ;
    const first = try std.testing.allocator.dupe(u8, try it.str(try it.eval(script)));
    defer std.testing.allocator.free(first);
    it.setGcStress(1);
    try std.testing.expectEqualStrings(first, try it.str(try it.eval(script)));
}

test "regexp: a text with a wide character keeps the offsets of its characters (#2404)" {
    try check(&.{
        .{ "set t \"\\u00e9[string repeat abcdefghij 5000]x\"; list [regexp -indices {x$} $t m] $m [string length $t]", "1 {50001 50001} 50002" },
    });
}

test "regexp: no match variables, -all, -inline, and fewer variables than groups (#2489)" {
    try check(&.{
        .{ "regexp {(a)(b)?c} xxabcxx", "1" },
        .{ "regexp -all {(\\d)(\\d)?} a12b3c456", "4" },
        .{ "regexp -inline -all {(\\d)(\\d)?} a12b3c4", "12 1 2 3 3 {} 4 4 {}" },
        .{ "list [regexp {(a)(b)(c)} xabcx m] $m", "1 abc" },
        .{ "list [regexp {(a)(b)(c)} xabcx m g] $m $g", "1 abc a" },
        .{ "regexp -all {a*} baaac", "3" },
        .{ "regexp -all -start 2 {(x)} xxxx", "2" },
        .{ "list [regexp -indices {(b+)} abbbc m g] $m $g", "1 {1 3} {1 3}" },
    });
}

test "regexp: a literal that each match needs, missing, found, after -start, and in regsub (#2489)" {
    try check(&.{
        .{ "regexp {ERROR (\\w+)} {INFO ok\nWARN x}", "0" },
        .{ "list [regexp {ERROR (\\w+)} {INFO ok\nERROR timeout} -> w] $w", "1 timeout" },
        .{ "regexp -start 5 {ab+c} abbcx", "0" },
        .{ "regexp -start 1 {ab+c} xabbcx", "1" },
        .{ "regexp -all {id=\\d+} {id=1 id=22 x}", "2" },
        .{ "regsub -all {to(do)} {a todo b todo} {<\\1>}", "a <do> b <do>" },
        .{ "regsub {miss} abc X", "abc" },
        .{ "regexp {(?:é日)+x} aé日é日x", "1" },
        .{ "regexp -nocase {ERROR} {an error}", "1" },
    });
}

test "a regexp search with one start gives the same match as before (ztcl#2489)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "regexp -indices {a[bc]*d} xxabcbdyy r; set r", "2 6" },
        .{ "regexp -nocase {HELLO\\s+world} {say hello   World!}", "1" },
        .{ "regexp {^ab|cd$} xxcd", "1" },
        .{ "regexp {^ab|cd$} xcdx", "0" },
        .{ "regexp -indices {(a|ab)(c|bcd)} abcd r; set r", "0 3" },
        .{ "regexp -all {[0-9]+} a12b345c6", "3" },
        .{ "regexp {(x+)\\1} axxxxb", "1" },
        .{ "regexp -inline {\\mfoo\\M} {a foo b}", "foo" },
        .{ "regexp -start 3 -indices {a+} aaxaa r; set r", "3 4" },
        .{ "regexp {a{2,3}b} xaaaab", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try evalStr(&it, c[0]));
}

test "raw text: each byte that starts no whole sequence is one character (ztcl#2383)" {
    const cmds = @import("cmds.zig");
    // Raw text comes from C: the commands test runs from then on.
    @import("stringcmd.zig").noteForeignText();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Short text, and long text with the count cache and the hints.
    try std.testing.expectEqual(@as(usize, 2), cmds.charCountOf(&it, "\xa0G"));
    try std.testing.expectEqual(@as(usize, 1), cmds.byteOf("\xa0G", 2, 1));
    try std.testing.expectEqual(@as(usize, 1), cmds.charAt(&it, "\xa0G", 2, 1));
    const s = try it.alloc().alloc(u8, 600);
    for (s, 0..) |*c, i| c.* = if (i % 3 == 0) 0xA0 else 'x';
    try std.testing.expectEqual(@as(usize, 600), cmds.charCountOf(&it, s));
    try std.testing.expectEqual(@as(usize, 600), cmds.charCountOf(&it, s));
    for ([_]usize{ 5, 500, 7, 599 }) |k| {
        try std.testing.expectEqual(k, cmds.byteAt(&it, s, 600, k));
        try std.testing.expectEqual(k, cmds.charAt(&it, s, 600, k));
    }
    // A whole sequence is one character in raw text too.
    try std.testing.expectEqual(@as(usize, 3), cmds.charCountOf(&it, "\xe2\x82\xac\x80!"));
}

test "string repeat: a NaN count is an integer too large to represent in Tcl 8.6" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    // cInt reads a NaN double as an overflow, as tclsh 8.6 does, for
    // string repeat, lrepeat, format %c, and a width.
    try std.testing.expectEqualStrings(
        \\ARITH IOVERFLOW {integer value too large to represent}|integer value too large to represent|ARITH IOVERFLOW {integer value too large to represent}|integer value too large to represent|ARITH IOVERFLOW {integer value too large to represent}|integer value too large to represent|ARITH IOVERFLOW {integer value too large to represent}|integer value too large to represent|ARITH IOVERFLOW {integer value too large to represent}|integer value too large to represent
    , try evalStr(&it,
        \\set r {}
        \\foreach c {nan -nan NaN} {
        \\    catch {string repeat a $c} m o
        \\    lappend r [dict get $o -errorcode] $m
        \\}
        \\catch {format %c nan} m o
        \\lappend r [dict get $o -errorcode] $m
        \\catch {format %*d nan 5} m o
        \\lappend r [dict get $o -errorcode] $m
        \\join $r |
    ));
}

test "string is: an empty class is ambiguous, not bad" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings(
        \\ambiguous class "": must be alnum, alpha, ascii, control, boolean, digit, double, entier, false, graph, integer, list, lower, print, punct, space, true, upper, wideinteger, wordchar, or xdigit|TCL LOOKUP INDEX class {}
    , try evalStr(&it, "catch {string is {} x} m o; join [list $m [dict get $o -errorcode]] |"));
}

test "a short part of a long string does not hold the string (ztcl#2667)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    _ = try it.eval(
        \\proc keep {body want} {
        \\    set kept {}
        \\    for {set i 0} {$i < 400} {incr i} {
        \\        set line "{\"id\":\"\u00e9 [format %030d $i]\",\"n\":[string repeat 7 40],\"body\":\"[string repeat x 100000]\"}"
        \\        lappend kept [eval $body]
        \\    }
        \\    list [llength $kept] [string equal [lindex $kept 7] $want]
        \\}
        \\set id "\u00e9 [format %030d 7]"
    );
    var bodies: std.ArrayList([2][]const u8) = .empty;
    defer bodies.deinit(std.testing.allocator);
    try bodies.appendSlice(std.testing.allocator, &.{
        .{ "string range $line 7 38", "$id" },
        .{ "string index $line 7", "\\u00e9" },
        .{ "string index $line 1", "{\"}" },
        .{ "string range $line 8 7", "{}" },
        .{ "regexp {\"id\":\"([^\"]*)\"} $line - x; set x", "$id" },
        .{ "lindex [regexp -inline {\"id\":\"([^\"]*)\"} $line] 1", "$id" },
    });
    if (@import("modules.zig").find("ztcl::json") != null) {
        _ = try it.eval("package require ztcl::json");
        try bodies.appendSlice(std.testing.allocator, &.{
            .{ "dict get [ztcl::json parse $line] id", "$id" },
            .{ "dict get [ztcl::json parse $line] n", "[string repeat 7 40]" },
            .{ "ztcl::json get $line id", "$id" },
        });
    }
    // The 400 lines have 40 MB, and the parts about 40 KB.
    it.mem_limit = 12 << 20;
    for (bodies.items) |b| {
        const got = evalStr(&it, try std.fmt.allocPrint(it.alloc(), "keep {{{s}}} {s}", .{ b[0], b[1] })) catch |e| {
            std.debug.print("{s}\n", .{b[0]});
            return e;
        };
        try std.testing.expectEqualStrings("400 1", got);
    }
}

test "string is names an empty class and an empty option as ambiguous, as tclsh does" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try std.testing.expectEqualStrings("ambiguous ambiguous ambiguous bad", try evalStr(&it,
        \\proc w c {catch $c m; lindex [split $m " "] 0}
        \\list [w {string is {} x}] [w {string is alnum {} x}] [w {string is alnum - x}] [w {string is zzz x}]
    ));
}
