//! Tests of the engine of `regex.zig`: the compute units of a search, and
//! the calls of `Matcher` that no command gives. The cases with a result
//! only are in tests/unit/strings.tcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const regex = tcl.regex;
const Interp = tcl.Interp;
const Matcher = regex.Matcher;
const compile = regex.compile;

/// The compute units that `script` costs.
fn unitsOf(script: []const u8) !u64 {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1 << 40;
    _ = try it.eval("set text [string repeat abcdefghij 20000]");
    const before = it.compute_limit;
    _ = try it.eval(script);
    return before - it.compute_limit;
}

test "regexp: an anchored pattern tries only the start position (ztcl#1912)" {
    // A search with \A or ^ costs as much on a long rest of the string
    // as on a short one: it does not try each later position.
    for ([_][]const u8{ "\\A", "^" }) |anchor| {
        var buf: [160]u8 = undefined;
        const near = try std.fmt.bufPrint(&buf, "regexp -indices -start 10 {{{s}[ \\t]+}} $text m", .{anchor});
        const long = try unitsOf(near);
        const far = try std.fmt.bufPrint(buf[80..], "regexp -indices -start 199990 {{{s}[ \\t]+}} $text m", .{anchor});
        const short = try unitsOf(far);
        try std.testing.expect(long <= short + 4);
    }
    // The results are those of tclsh 8.6.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval(
        \\set s "ab  cd"
        \\list [regexp -indices -start 2 {\A[ ]+} $s m] $m [regexp -start 1 {\A[ ]+} $s] [regexp {^a|^b} b] [regexp -inline -all {\A.} abc] [regsub -all {^.} abc X]
    );
    try std.testing.expectEqualStrings("1 {2 3} 0 1 {a b c} Xbc", try it.str(v));
}

test "regexp: the captures after a starred group take linear time (ztcl#2343)" {
    // The split of a concatenation does not try each end of the starred
    // group, so 4 times the text costs about 4 times the units.
    const small = try unitsOf("regexp {git\\s+(\\S+\\s+)*push\\y(.*)} \"git push -u origin fix-1 # [string repeat x 1000]\" - a b");
    const large = try unitsOf("regexp {git\\s+(\\S+\\s+)*push\\y(.*)} \"git push -u origin fix-1 # [string repeat x 4000]\" - a b");
    try std.testing.expect(large <= 5 * small);
    // The results are those of tclsh 8.6.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval(
        \\set cmd "git push -u origin fix-1 # [string repeat x 4000]"
        \\list [regexp -indices {git\s+(\S+\s+)*push\y(.*)} $cmd m a b] $m $a [lindex $b 0] [regexp -inline -indices {git\s+(\S+\s+)*push\y(.*)} "git x  -u  origin push fix"] [regexp -inline {(a+?)(a*)(b+|ab)} xaaabx]
    );
    try std.testing.expectEqualStrings("1 {0 4026} {-1 -1} 8 {{0 25} {11 17} {22 25}} {aaab a aa b}", try it.str(v));
}

test "regexp: the passes of a repeat in a group take linear time" {
    // 4 times the text costs about 4 times the units, for a repeat with
    // no group and for one with groups.
    for ([_][]const u8{ "^((?:@\\[a-z\\]+)+)", "^((?:@\\[a-z\\]+){2,})", "^((@\\[a-z\\]+)|x)*$" }) |re| {
        var buf: [160]u8 = undefined;
        const small = try unitsOf(try std.fmt.bufPrint(&buf, "regexp \"{s}\" [string repeat @a 500] - a b", .{re}));
        const large = try unitsOf(try std.fmt.bufPrint(&buf, "regexp \"{s}\" [string repeat @a 2000] - a b", .{re}));
        try std.testing.expect(large <= 5 * small);
    }
    // The results are those of tclsh 8.6. The last pass of the greedy
    // `(a|ab)*` cannot take the longest text first: then nothing matches
    // the rest.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval(
        \\set r {}
        \\foreach {re s} {
        \\    {^((?:@[a-z]+)+)}          @ab@cd@ef@gh
        \\    {^((@[a-z]+)|(;))*$}       @ab;@cd;;@gh
        \\    {^((a|ab)(c|bcd)?)*$}      abcdabcdabcac
        \\    {^((a|ab)(c|bcd)?)*?$}     abcdabcdabcac
        \\    {^((a|ab)(c|bcd)?)*$}      abcdabcdabcax
        \\} { lappend r [regexp -inline -indices $re $s] }
        \\set r
    );
    try std.testing.expectEqualStrings("{{0 11} {0 11}} {{0 11} {9 11} {9 11} {-1 -1}} {{0 12} {11 12} {11 11} {12 12}} {{0 12} {11 12} {11 11} {12 12}} {}", try it.str(v));
}

test "regexp: a back reference takes no cubic time (ztcl#2599)" {
    // With no match, each start costs a constant count of units here.
    const small = try unitsOf("regexp {(\\w+)\\s+\\1} [string repeat {abc def } 200]");
    const large = try unitsOf("regexp {(\\w+)\\s+\\1} [string repeat {abc def } 800]");
    try std.testing.expect(large <= 5 * small);
    // A long text between the group and its back reference.
    const near = try unitsOf("regexp {<(\\w+)>.*</\\1>} \"<a>[string repeat <b>x</c> 100]</a>\"");
    const far = try unitsOf("regexp {<(\\w+)>.*</\\1>} \"<a>[string repeat <b>x</c> 400]</a>\"");
    try std.testing.expect(far <= 5 * near);
}

test "regexp: canMatch gives the first start that more text could finish" {
    // reg-32 of Tcl 9.1: on "asd asd" each of these can only match after
    // the end, and \Z before more pattern never can.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_]struct { pat: []const u8, want: ?usize }{
        .{ .pat = "blah", .want = 7 },
        .{ .pat = "s%$", .want = 7 },
        .{ .pat = "[^d]%$", .want = 7 },
        .{ .pat = "\\Zx", .want = null },
    };
    for (cases) |c| {
        const re = try compile(&it, c.pat, .{});
        var m = try Matcher.init(&it, re, "asd asd");
        try std.testing.expect(!try m.search(0));
        try std.testing.expectEqual(c.want, try m.canMatch());
    }
}

test "regexp: expectStart gives the last place with no live attempt (#2383)" {
    // reg-29 of Tcl 9.1: the start of the extent of REG_EXPECT.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_]struct { pat: []const u8, text: []const u8, want: usize }{
        .{ .pat = "def", .text = "abc", .want = 3 },
        .{ .pat = "abc", .text = "abab", .want = 0 },
        .{ .pat = "abc", .text = "abdab", .want = 3 },
        .{ .pat = "abc", .text = "abc", .want = 0 },
        .{ .pat = "abc+", .text = "xyabcdd", .want = 7 },
        .{ .pat = "abc+?", .text = "xyabc", .want = 5 },
        .{ .pat = "abc+?", .text = "xyabcc", .want = 6 },
    };
    for (cases) |c| {
        const re = try compile(&it, c.pat, .{});
        var m = try Matcher.init(&it, re, c.text);
        try std.testing.expectEqual(c.want, try m.expectStart());
    }
}

test "regexp: the DFA of the capture pass gives the captures and the units of the simulation" {
    const cases = [_][]const u8{
        "regexp {^(\\S+) \\S+ \\S+ \\[([^\\]]+)\\] \"(\\S+) (\\S+) [^\"]*\" (\\d+) (\\d+)} {10.0.0.1 - - [10/Oct/2000:13:55:36 -0700] \"GET /a.gif HTTP/1.0\" 200 2326} -> a b c d e f; list $a $b $c $d $e $f",
        "regexp {^(#{1,6}) (.*)$} {### A title here} -> h t; list $h $t",
        "regexp {(\\w+)\\s+(\\w+)\\y(.*)} {  hello   world and more words} -> a b c; list $a $b $c",
        "regexp -all -inline {(?:^|,)(?:\"([^\"]*)\"|([^,]*))} {a,\"b,c\",,d e,f}",
        "regexp {^(?:([^:/?#]+):)?(?://([^/?#]*))?([^?#]*)(?:\\?([^#]*))?(?:#(.*))?$} {http://example.com:80/p/a/t/h?q=1#frag} -> s a p q f; list $s $a $p $q $f",
        "regexp {(a|ab)(c|bcd)(d*)} {xxabcdyy abcd} -> x y z; list $x $y $z",
        "regsub -all {\\[([^\\]]+)\\]\\(([^)]+)\\)} {see [one](u1) and [two](u2) here} {<\\2|\\1>}",
        "regexp {(\u{e9}+)(\\w*)} \"caf\\u00e9\\u00e9\\u00e9s ok\" -> a b; list $a $b",
        "regexp -all -inline {[a-z]+} {the quick, brown fox; jumps over 12 lazy dogs}",
        "regexp -all -inline {\\y\\w+\\y} {one two  three-four}",
        "regexp -all -inline -line {^\\w+$} \"ab\\ncd ef\\ngh\"",
        "regexp -inline {a+?b*?} {xxaaabbb}",
        "regexp -all -inline {\\w+(?=,)} {a,bb,ccc}",
        "regexp {^(a|b)*a(a|b)(a|b)(a|b)(a|b)(a|b)(a|b)(a|b)$} [string repeat abbabaabbbaababbab 20]",
        "regexp {^((a|b)*)a((a|b)(a|b)(a|b)(a|b)(a|b)(a|b))(.*)$} [string repeat abbabaabbbaababbab 20] -> x y z w; list [string length $x] $z $w",
        "regexp -all -inline {[0-9]+} \"x1 22 \\u00e9333 4444\"",
    };
    for (cases) |script| {
        var res: [3][]u8 = undefined;
        var units: [3]u64 = undefined;
        for (0..3) |k| {
            regex.part_dfa = k > 0;
            defer regex.part_dfa = true;
            var it: Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            it.compute_limit = 1 << 40;
            // The third run uses the states that the second run made.
            if (k == 2) _ = try it.eval(script);
            const before = it.compute_limit;
            const v = try it.eval(script);
            units[k] = before - it.compute_limit;
            res[k] = try std.testing.allocator.dupe(u8, try it.str(v));
        }
        defer for (res) |r| std.testing.allocator.free(r);
        try std.testing.expectEqualStrings(res[0], res[1]);
        try std.testing.expectEqualStrings(res[0], res[2]);
        try std.testing.expectEqual(units[0], units[1]);
        try std.testing.expectEqual(units[0], units[2]);
    }
}

test "regexp: a bracket with many ranges out of order (ztcl#2599)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The ranges I..I+I%5 overlap, meet, or leave a gap, and come in an
    // order that is not sorted. The list `in` has the expected characters.
    try std.testing.expectEqualStrings("", try it.str(try it.eval(
        \\set set {}
        \\for {set i 0} {$i < 900} {incr i} {
        \\    set lo [expr {0x4000 + ($i * 577) % 4000}]
        \\    append set [format %c-%c $lo [expr {$lo + $i % 5}]]
        \\    for {set c $lo} {$c <= $lo + $i % 5} {incr c} {set in($c) 1}
        \\}
        \\set bad {}
        \\for {set c 0x3FF0} {$c < 0x5010} {incr c} {
        \\    set x [format %c $c]
        \\    set want [info exists in([expr {$c + 0}])]
        \\    if {[regexp "\[$set\]" $x] != $want} {lappend bad $c}
        \\    if {[regexp "\[^$set\]" $x] == $want} {lappend bad ^$c}
        \\}
        \\set bad
    )));
}

test "regexp: a repeat with no text has no pass, so its groups are unset" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The results are those of tclsh 8.6. A repeat with a minimum has its pass.
    try std.testing.expectEqualStrings("(c?)* {-1 -1} (c?)*? {-1 -1} (c?){0,3} {-1 -1} (c*)* {-1 -1} " ++
        "(c?|b)* {-1 -1} (c?)+ {1 0} (c?){2,} {1 0} ((c?)*) {1 0}", try it.str(try it.eval(
        \\set out {}
        \\foreach p {(c?)* (c?)*? (c?){0,3} (c*)* (c?|b)* (c?)+ (c?){2,} ((c?)*)} {
        \\    regexp -indices "^x$p\$" x - g
        \\    lappend out $p $g
        \\}
        \\set out
    )));
    try std.testing.expectEqualStrings("{0 -1} {0 -1} {-1 -1}", try it.str(try it.eval("regexp -indices -inline {^((c?)*)$} {}")));
}

test "lsearch, switch, regexp, and regsub read their options as tclsh 8.6 (ztcl#2599)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const must = "must be -all, -ascii, -bisect, -decreasing, -dictionary, -exact, -glob, -increasing, -index, -inline, -integer, -nocase, -not, -real, -regexp, -sorted, -start, or -subindices";
    const cases = [_][2][]const u8{
        // lsearch takes a unique prefix, and says ambiguous for more than one.
        .{ "lsearch -regex {a b} a", "0" },
        .{ "lsearch -noc {a b} a", "0" },
        .{ "lsearch -r {a b} a", "ambiguous option \"-r\": " ++ must },
        .{ "lsearch - {a b} a", "ambiguous option \"-\": " ++ must },
        // switch too, for an empty prefix.
        .{ "switch - a a A", "ambiguous option \"-\": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --" },
        // regexp -about wants the pattern and reads no more.
        .{ "regexp -about {a} a", "0 {}" },
        .{ "regexp -about {a} a extra", "0 {}" },
        // regexp and regsub read the index of -start while they read the
        // options, before the pattern and before the count of the words.
        .{ "regexp -start 1.5 {(a} aaa", "bad index \"1.5\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "regexp -start 1.5", "bad index \"1.5\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "regsub -start 1.5 {(a} aaa X", "bad index \"1.5\": must be integer?[+-]integer? or end?[+-]integer?" },
        // lsearch compiles the pattern before it reads the list or -start.
        .{ "lsearch -regexp -start 9 {a} {(}", "couldn't compile regular expression pattern: parentheses () not balanced" },
        .{ "lsearch -regexp -start 1.5 {a} {(}", "couldn't compile regular expression pattern: parentheses () not balanced" },
        .{ "lsearch -regexp -index 1 {a} {(}", "couldn't compile regular expression pattern: parentheses () not balanced" },
    };
    for (cases) |c| {
        var buf: [512]u8 = undefined;
        const script = try std.fmt.bufPrint(&buf, "catch {{{s}}} r; set r", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "lsearch and binary give the error codes of tclsh 8.6 (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    const cases = [_][2][]const u8{
        .{ "lsearch -start {3 4} 3", "TCL ARGUMENT MISSING" },
        .{ "lsearch -index {3 4} 3", "TCL ARGUMENT MISSING" },
        .{ "lsearch -subindices {a b} a", "TCL OPERATION LSEARCH BAD_OPTION_MIX" },
        .{ "binary decode hex -bogus 41", "TCL LOOKUP INDEX option -bogus" },
        .{ "binary encode base64 -bogus 12 plum", "TCL LOOKUP INDEX option -bogus" },
        .{ "binary encode uuencode -bogus 12 plum", "TCL LOOKUP INDEX option -bogus" },
        .{ "binary encode {} a", "TCL LOOKUP SUBCOMMAND {}" },
        .{ "binary foo", "TCL LOOKUP SUBCOMMAND foo" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; dict get $o -errorcode", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "regexp: a search that begins at the first run gives the matches of one that does not" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var prng = std.Random.DefaultPrng.init(2026);
    const r = prng.random();
    const pats = [_][]const u8{ "\\m[0-9a-f]{7,40}\\M", "[0-9a-f]{7}", "([ab]{3})(c|\\1)?", "^[a-f]{3,}", "a{4,}?b", "(?:(x{3,5}))y*", "\\y[a-z]{3}$", "[ab]{3}(?=c)" };
    const parts = [_][]const u8{ "a", "ab", "abc", "ff00", "0123456", "x", "xxxx", "y", " ", "\n", "-", "G", "\u{e9}", "\u{20ac}" };
    var hits: usize = 0;
    for (pats) |pat| {
        const re = try regex.compile(&it, pat, .{});
        try std.testing.expect(re.run != null);
        var slow = re.*;
        slow.run = null;
        for (0..400) |_| {
            var text: std.ArrayList(u8) = .empty;
            for (0..r.uintLessThan(usize, 60)) |_| try text.appendSlice(it.alloc(), parts[r.uintLessThan(usize, parts.len)]);
            var m = try Matcher.init(&it, re, text.items);
            var n = try Matcher.init(&it, &slow, text.items);
            var from: usize = 0;
            while (from <= text.items.len) {
                const found = try n.search(from);
                try std.testing.expectEqual(found, try m.search(from));
                if (!found) break;
                hits += 1;
                try std.testing.expectEqualSlices(?usize, n.caps, m.caps);
                from = @max(from + 1, n.caps[1].?);
                while (from < text.items.len and text.items[from] & 0xC0 == 0x80) from += 1;
            }
        }
    }
    try std.testing.expect(hits > 1000);
    // A set with more than ASCII, a short run, and a run that can be empty have none.
    for ([_][]const u8{ "\\w{7}", "[^a]{7}", "[a\u{e9}]{7}", "a{2}", "a*", "a{3}|b", "(?=a{3})b" }) |pat| {
        try std.testing.expect((try regex.compile(&it, pat, .{})).run == null);
    }
}
