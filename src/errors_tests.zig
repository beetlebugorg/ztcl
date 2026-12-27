//! Tests of errors and places: messages, error codes, `return -options`,
//! and `info frame`.
//!
//! tcl9_tests.zig has the other differences of Tcl 9.1.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const check = testkit.check;

test "a syntax error in eval runs the commands before it, and its trace names the command (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // parseOld-10.14 of Tcl, and the trace of tclsh 8.6.
    const got = try it.str(try it.eval(
        \\set r [catch {eval "set q 1\nset b \[foo\nputs x"} m]
        \\list $r $m $q $::errorInfo $::errorCode
    ));
    try std.testing.expectEqualStrings(
        \\1 {missing close-bracket} 1 {missing close-bracket
        \\    while executing
        \\"set b ["
        \\    ("eval" body line 2)
        \\    invoked from within
        \\"eval "set q 1\nset b \[foo\nputs x""} NONE
    , got);
}

test "Tcl 9.1: the error codes of const and trace, and an index outside 64 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "const X 1; set X 5", "TCL WRITE VARNAME" },
        .{ "incr X", "TCL WRITE CONST" },
        .{ "unset X", "TCL UNSET CONST" },
        .{ "const A(a) 1", "TCL LOOKUP CONST" },
        .{ "trace variable x w foo", "TCL LOOKUP INDEX option variable" },
        .{ "trace bogus", "TCL LOOKUP INDEX option bogus" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s}}} m o; dict get $o -errorcode", .{c[0]});
        defer std.testing.allocator.free(script);
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
    try std.testing.expectEqualStrings("{} {} {a b c} {}", try it.str(try it.eval("list [lindex {a b c} 18446744073709551616] [string index abc 99999999999999999999] [lrange {a b c} 0 18446744073709551616] [lindex {a b c} end-18446744073709551616]")));
}

test "a script file with CR LF line ends: a backslash at the end of a line joins the lines" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("2 3", try it.str(try it.evalFile("set x [list a \\\r\n b]\r\nset y \"p\rq\"\r\nlist [llength $x] [string length $y]\r\n")));
    try std.testing.expectEqualStrings("1", try it.str(try it.evalFile("set x 1\n\x1aset x 2\n")));
    try std.testing.expectEqualStrings("a\nb", try tcl.Interp.scriptLines(std.testing.allocator, "a\nb"));
}

test "an error in a literal body of for or try has its line in the script, for the line of the ztcl program" {
    const cases = [_]struct { script: []const u8, line: u32, trace: []const u8 }{
        .{ .script = "set n 3\nfor {set i 0} {$i < $n} {incr i} {\n    set a 1\n    set r [expr {$nope + 1}]\n}\n", .line = 4, .trace = "can't read \"nope\": no such variable\n    while executing\n\"expr {$nope + 1}\"" },
        .{ .script = "try {\n    set q 1\n    error \"in try\"\n} finally {\n    set z 1\n}\n", .line = 3, .trace = "in try\n    while executing\n\"error \"in try\"\"" },
        .{ .script = "proc p {} {\n    try {\n        set b 2\n        error boom\n    } on ok {} {}\n}\np\n", .line = 7, .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"p\" line 4)\n    invoked from within\n\"p\"" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try std.testing.expectError(error.TclError, it.eval(c.script));
        try std.testing.expectEqual(c.line, it.err.proc_line);
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
    }
}

test "an error in a body of for, while, if, or foreach of the top level of a file has the context lines of tclsh (#627)" {
    const cases = [_]struct { script: []const u8, file_line: u32, line: u32, trace: []const u8 }{
        .{ .script = "set a 1\nfor {set i 0} {$i < 3} {incr i} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (\"for\" body line 3)\n    invoked from within\n\"for {set i 0} {$i < 3} {incr i} {\n    set x 1\n    set y $nope\n}\"" },
        .{ .script = "set a 1\nwhile {1} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (\"while\" body line 3)\n    invoked from within\n\"while {1} {\n    set x 1\n    set y $nope\n}\"" },
        .{ .script = "set a 1\nif {1} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    invoked from within\n\"if {1} {\n    set x 1\n    set y $nope\n}\"" },
        .{ .script = "set a 1\nforeach i {1 2} {\n    set x 1\n    set y $nope\n}\n", .file_line = 4, .line = 2, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (\"foreach\" body line 3)\n    invoked from within\n\"foreach i {1 2} {\n    set x 1\n    set y $nope\n}\"" },
        // A proc compiles its body, as in Tcl: no line of the loop.
        .{ .script = "proc p {} {\n    for {set i 0} {$i < 2} {incr i} {\n        set y $nope\n    }\n}\np\n", .file_line = 0, .line = 6, .trace = "can't read \"nope\": no such variable\n    while executing\n\"set y $nope\"\n    (procedure \"p\" line 3)\n    invoked from within\n\"p\"" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try std.testing.expectError(error.TclError, it.evalFile(c.script));
        try std.testing.expectEqual(c.file_line, it.err.file_line);
        try std.testing.expectEqual(c.line, it.err.proc_line);
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
        // `eval` runs the same text as one script. Tcl compiles its `for`,
        // `while`, and `if`, so the trace has no line of them.
        var plain: tcl.Interp = undefined;
        try plain.init(std.testing.allocator);
        defer plain.deinit();
        try std.testing.expectError(error.TclError, plain.eval(c.script));
        try std.testing.expectEqual(@as(u32, 0), plain.err.file_line);
        if (c.file_line != 0 and std.mem.indexOf(u8, c.script, "foreach") == null) try std.testing.expect(std.mem.indexOf(u8, try plain.str(plain.last_info), "invoked from within") == null);
    }
}

test "a command whose word failed logs a frame at the top level of a file, and no frame in a body of a condition or a loop" {
    const cases = [_]struct { script: []const u8, trace: []const u8 }{
        // The top level of a file and a command substitution: a frame.
        .{ .script = "proc f {} {error boom}\nset v [f]\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"\n    invoked from within\n\"set v [f]\"" },
        .{ .script = "proc f {} {error boom}\nputs [f]\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"\n    invoked from within\n\"puts [f]\"" },
        // A condition of `while`, `if`, or `expr` is a body: no frame.
        .{ .script = "proc f {} {error boom}\nwhile {[set v [f]]} {}\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"\n    invoked from within\n\"while {[set v [f]]} {}\"" },
        .{ .script = "proc f {} {error boom}\nif {[set v [f]]} {}\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"\n    invoked from within\n\"if {[set v [f]]} {}\"" },
        .{ .script = "proc f {} {error boom}\nexpr {[set v [f]]}\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"\n    invoked from within\n\"expr {[set v [f]]}\"" },
        .{ .script = "proc f {} {error boom}\nif 0 {} elseif {[set v [f]]} {}\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"\n    invoked from within\n\"if 0 {} elseif {[set v [f]]} {}\"" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try std.testing.expectError(error.TclError, it.evalFile(c.script));
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
    }
}

test "an error in an arm of a compiled switch gives the line of the arm, not the line of the switch" {
    const cases = [_]struct { script: []const u8, trace: []const u8 }{
        // The one list of patterns and bodies: the body is a part of the
        // one word, and Tcl gives the line of the failing command, with
        // no "arm" context line (tclsh 8.6).
        .{ .script = "proc a {} {\nswitch x {\ndefault {\nerror boom\n}\n}\n}\na\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"a\" line 4)\n    invoked from within\n\"a\"" },
        // A second line of an arm body.
        .{ .script = "proc c {} {\nswitch x {\ndefault {\nset y 1\nerror boom\n}\n}\n}\nc\n", .trace = "boom\n    while executing\n\"error boom\"\n    (procedure \"c\" line 5)\n    invoked from within\n\"c\"" },
    };
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try std.testing.expectError(error.TclError, it.evalFile(c.script));
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
    }
}

test "return -level takes a level above 32 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The cast of the level to 32 bits gave a panic with safety checks,
    // and the level 0 with none: `catch` then gave the code 0.
    const cases = [_][2][]const u8{
        .{ "catch {return -level 4294967296 x} r; list $r", "x" },
        .{ "catch {return -level 4294967296 x}", "2" },
        .{ "catch {return -level 9223372036854775807 x}", "2" },
        .{ "catch {return -level 2147483648 x}", "2" },
        .{ "catch {return -level 4294967295 x}", "2" },
        .{ "catch {return -level 1 x}", "2" },
        .{ "catch {return -level 0 x}", "0" },
        .{ "proc p {} {return -level 4294967296 x}; catch {p}", "2" },
        .{ "catch {return -level -1 x} r; set r", "bad -level value: expected non-negative integer but got \"-1\"" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "errorline: a catch in a proc and return -options (#2424)" {
    try check(&.{
        // -errorline of a catch in a proc counts from the first line of the
        // body, as Tcl compiles the catch into the body.
        .{ "proc d {} {set x 1; error boom}; proc e {} {\nset z 0\nif {[catch {d} r o]} {return [dict get $o -errorline]}\n}; e", "3" },
        .{ "proc d {} {error boom}; proc e {} {\nset z 0\ncatch {\n  set q 1\n  d\n} r o\ndict get $o -errorline\n}; e", "5" },
        // return -options with -errorline gives the line of the proc in the
        // trace, also inside an if.
        .{ "proc m {} {\nif {[catch {error boom} r o]} {\nif 1 {return -options $o $r}\n}\n}; catch m x o; lindex [split [dict get $o -errorinfo] \\n] end-2", "    (procedure \"m\" line 2)" },
        // A later error of another proc has its own line again.
        .{ "proc n {} {\nset a 1\nerror later\n}; catch n x o; lindex [split [dict get $o -errorinfo] \\n] end-2", "    (procedure \"n\" line 3)" },
    });
}

test "errorinfo: the line of a proc for a call in an expression" {
    // The lines are those of tclsh. The place of the call counts, and not
    // the first line of the proc or of the expression.
    const trace = "proc bad {} {error boom}; proc line {} {catch p m o; regexp {\"p\" line (\\d+)} [dict get $o -errorinfo] -> n; set n}; proc p {} {\nset x 1\n";
    try check(&.{
        .{ trace ++ "expr {[bad] + 1}\n}; line", "3" },
        .{ trace ++ "if {[bad]} {}\n}; line", "3" },
        .{ trace ++ "if 0 {\n} elseif {[bad]} {\n}\n}; line", "4" },
        .{ trace ++ "while {[bad]} {}\n}; line", "3" },
        .{ trace ++ "for {set i 0} {[bad]} {incr i} {}\n}; line", "3" },
        .{ trace ++ "return [expr {[bad]}]\n}; line", "3" },
        .{ trace ++ "if 1 {\nset y [expr {1 + [bad]}]\n}\n}; line", "4" },
        .{ trace ++ "foreach i {1 2} {\nset y [expr {$i +\n[bad]}]\n}\n}; line", "5" },
        // The expression has more than one line, and starts with one.
        .{ trace ++ "\nexpr {1 +\n[bad]}\n}; line", "5" },
        .{ trace ++ "expr {\nabs([bad])}\n}; line", "4" },
        .{ trace ++ "expr {\"a[bad]\" eq {b}}\n}; line", "3" },
        // A body in a command of the expression.
        .{ trace ++ "expr {1 +\n[if 1 {\nset y 2\nbad\n}]}\n}; line", "6" },
        .{ trace ++ "if {[expr {\n[bad]}]} {}\n}; line", "4" },
    });
}

test "info frame: levels, places, and coroutines" {
    try check(&.{
        .{ "info frame", "1" },
        .{ "proc f {} {info frame}; f", "2" },
        .{ "proc f {} {\n  set a(3) ok\n  subst {$a([dict get [info frame 0] line])}\n}; f", "ok" },
        // A proc whose body is a variable: the line of a command in the arm
        // of a switch, in a braced expression, and in a catch (#2413,
        // #2414, #2415).
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\nset w b\nswitch $w { b {\n set v [at] } }\nset v}; proc g {} $b; g}; f", "4" },
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\nset v [expr {\n  [at]}]\nset v}; proc g {} $b; g}; f", "3" },
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\ncatch { switch x { x {\n set v [at] } } }\nset v}; proc g {} $b; g}; f", "3" },
        .{ "proc at {} {dict get [info frame -1] line}; proc f {} {set b {\nset w b\nforeach i 1 { catch { switch $w { b {\n set v [at] } } } }\nset v}; proc g {} $b; g}; f", "4" },
        .{ "eval {info frame}", "2" },
        .{ "proc f {} {if 1 {info frame}}; f", "2" },
        .{ "proc f {} {set b {info frame 0}; proc g {} $b; g}; f", "type proc line 1 cmd {info frame 0} proc ::g level 0" },
        .{ "proc f {} \"\n\n  info frame 0\"; f", "type proc line 3 cmd {info frame 0} proc ::f level 0" },
        .{ "proc f {} {g}; proc g {} {info frame -1}; dict get [f] cmd", "g" },
        .{ "proc f {} {uplevel 1 {info frame 0}}; f", "type eval line 1 cmd {info frame 0} proc ::f" },
        .{ "namespace eval a {info frame 0}", "type eval line 1 cmd {info frame 0} level 0" },
        .{ "eval [list info frame 0]", "type eval line 1 cmd {info frame 0} level 0" },
        .{ "apply {{} {info frame 0}}", "type proc line 1 cmd {info frame 0} lambda {{} {info frame 0}} level 0" },
        .{ "info frame 2", "!bad level \"2\"" },
        .{ "info frame -1", "!bad level \"-1\"" },
        .{ "info frame x", "!expected integer but got \"x\"" },
        .{ "info frame 1 2", "!wrong # args: should be \"info frame ?number?\"" },
        .{ "oo::class create c {method m {} {info frame 0}}; [c new] m", "type proc line 1 cmd {info frame 0} method m class ::c level 0" },
        // A command substitution of `subst` is a level of type eval, but
        // Tcl compiles the subst of a literal word in a proc into its
        // level (#982).
        .{ "subst {[info frame 0]}", "type eval line 1 cmd {info frame 0} level 0" },
        .{ "proc f {} {\n\n subst {[info frame 0]}}; f", "type proc line 3 cmd {info frame 0} proc ::f level 0" },
        .{ "proc f {} {set x {[info frame 0]}; subst $x}; f", "type eval line 1 cmd {info frame 0} proc ::f level 0" },
        // A word of `{*}` is no literal word that gives a place.
        .{ "eval {*}{info frame 0}", "type eval line 1 cmd {info frame 0} level 0" },
    });
    if (!@import("coro.zig").supported) return;
    try check(&.{
        // A resume joins the levels of the coroutine to the levels of the
        // resumer (Tcl coroutine-3.2).
        .{ "proc a {} {while 1 {yield [info frame]}}; proc b {} foo; coroutine foo a; set l1 [foo]; set l2 [b]; expr {$l2 - $l1}", "1" },
        .{ "dict get [coroutine X coroutine Y info frame 0] cmd", "coroutine X coroutine Y info frame 0" },
    });
}

test "info frame: the lines of the backslash-newlines of a braced word" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A braced word with a backslash-newline has a space in its value, so
    // the parse of the value has one line less for each of them. The
    // lines of info frame count them, as in Tcl (info-30.*).
    const script =
        \\if {1} {
        \\    set a \
        \\        [dict get [info frame 0] line]
        \\}
        \\proc p {} {
        \\    set b \
        \\        [dict get [info frame 0] line]
        \\    return $b
        \\}
        \\set c \
        \\    [dict get [info frame 0] line]
        \\proc q {body} { uplevel 1 $body }
        \\q {
        \\    set d \
        \\        [dict get [info frame 0] line]
        \\}
        \\proc r {} {
        \\    if {1} \
        \\        {
        \\            return \
        \\                [dict get [info frame 0] line]
        \\        }
        \\}
        \\list $a [p] $c $d [r]
    ;
    try std.testing.expectEqualStrings("3 7 11 15 21", try it.str(try it.evalFile(script)));
}

test "info frame: the lines of an arm of a switch with no --" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The compiler gives the list of arms the form of a list, and an arm
    // with the text of another arm got the commands of that one. Each
    // call gets the line it is on in the body of the proc (#2413).
    const script =
        \\proc at {} { dict get [info frame -1] line }
        \\proc run {body} { proc p {} $body; p }
        \\run {
        \\    set w b
        \\    set r [switch $w { b { at } }]
        \\    lappend r [switch -- $w { b { list [at] } }]
        \\    foreach i 1 {
        \\        switch $w {
        \\            b {
        \\                lappend r [at]
        \\            }
        \\        }
        \\    }
        \\    set r
        \\}
    ;
    try std.testing.expectEqualStrings("3 4 8", try it.str(try it.evalFile(script)));
}

test "Tcl 9.1 messages and forms of the expression and list commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        // The compiled order of the arguments of a mathop command.
        .{ "catch {tcl::mathop::+ x 0} m; set m", "cannot use non-numeric string \"x\" as left operand of \"+\"" },
        .{ "catch {tcl::mathop::+ 0 x} m; set m", "cannot use non-numeric string \"x\" as right operand of \"+\"" },
        .{ "catch {tcl::mathop::+ x} m; set m", "cannot use non-numeric string \"x\" as left operand of \"+\"" },
        .{ "catch {tcl::mathop::& 1 2 3.0} m; set m", "cannot use floating-point value \"3.0\" as left operand of \"&\"" },
        .{ "catch {tcl::mathop::** 1 x 1} m; set m", "cannot use non-numeric string \"x\" as left operand of \"**\"" },
        // A math function reads its argument as Tcl 8.6 does, with "a list".
        .{ "catch {expr {isqrt({a b})}} m; set m", "expected number but got a list" },
        .{ "catch {expr {sqrt(NaN)}} m; set m", "floating point value is Not a Number" },
        .{ "catch {expr {min()}} m; set m", "not enough arguments for math function \"min\"" },
        .{ "expr {max# comment\n(1,2)}", "2" },
        .{ "catch {if {\"0 < 3\"} {}} m; set m", "expected boolean value but got a list" },
        // Index words.
        .{ "catch {string index abcd en} m; string match {bad index*} $m", "1" },
        .{ "catch {string index abcd {end- 1}} m; string match {bad index*} $m", "1" },
        .{ "string index abcd {end-1 }", "c" },
        .{ "tcl_endOfWord {ab cd} {}", "2" },
        .{ "set x \\{; catch {lindex {a b c} $x} m; set m", "bad index \"{\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "set l {x y}; catch {lpop l {1 0}} m; string match {bad index*} $m", "1" },
        .{ "lsearch -subindices -index end {{1 a}} a", "0 1" },
        .{ "catch {lsearch -index -2 a a} m; set m", "index \"-2\" out of range" },
        // The switch variables: the index variable is set first.
        .{ "set x -; set y -; catch {switch -regexp -indexvar x -matchvar y(y) abc {. {}}}; list $x $y", "{{0 0}} -" },
        // The regexp text and the escape \\z.
        .{ "catch {regexp (*) a} m; set m", "cannot compile regular expression pattern: invalid quantifier operand" },
        .{ "regexp {a\\z} a", "1" },
        // lseq.
        .{ "catch {lseq 1 7 or 3} m; set m", "bad operation \"or\": must be .., to, count, or by" },
        .{ "lseq 5 by 2", "0 2 4 6 8" },
        .{ "list [lseq 0 count 3.0] [lseq 3.0]", "{0 1 2} {0 1 2}" },
        .{ "catch {lseq 3.1} m; set m", "expected integer but got \"3.1\"" },
        .{ "catch {lseq 0x7fffffffffffffff count 2} m; set m", "invalid arithmetic series parameter values" },
        .{ "catch {lseq 0xfffffffffffffffe 0xffffffffffffffff} m; set m", "integer value too large to represent" },
        .{ "lseq Inf count 3", "Inf Inf Inf" },
        // lappend has no read trace in each form.
        .{ "array set a {}; proc nonull {v k o} {error no}; trace add variable a read nonull; lappend a(k) v", "v" },
        .{ "unset a; unset -nocomplain ::r; trace add variable a read foo; proc foo {args} {append ::r $args}; lappend a(b) x; set ::r", "a b read" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "Tcl 9.1 level words, array for, return options, and try variable lists" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const got = try it.str(try it.eval(
        \\set r {}
        \\lappend r [catch {apply {{} {uplevel -1 {}}}} m] $m
        \\lappend r [catch {apply {{} {uplevel 0.2 {}}}} m] $m
        \\array set a {a 1 b 2 c 3}
        \\lappend r [catch {array for {k v} a {unset a(c)}} m] $m
        \\catch {return -level 0 -options {-options {-foo 1} -options {-bar 2}}} -> o
        \\lappend r $o
        \\lappend r [catch {return -errorstack a x} m] $m
        \\try {list} on ok {x y z} {lappend r ok3}
        \\set r
    ));
    try std.testing.expectEqualStrings(
        "1 {bad level \"-1\"} 1 {invalid command name \"0.2\"} 1 {array changed during iteration} {-foo 1 -bar 2 -code 0 -level 0} 1 {forbidden odd-sized list for -errorstack: \"a\"} ok3",
        got,
    );
}

test "return -options with deep nesting is an error under Tcl 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const got = try it.str(try it.eval(
        \\set o {-x 1}
        \\for {set i 0} {$i < 200000} {incr i} {set o [list -options $o]}
        \\catch {return -level 0 -options $o}
    ));
    try std.testing.expect(got.len > 0);
}

test "an error of interp eval in Tcl 9 names the line of the script" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("divide by zero\n    invoked from within\n\"expr {1/0}\"\n    (\"interp eval\" body line 3)", try it.str(try it.eval(
        \\set i [interp create]
        \\catch {$i eval "#1\n#2\nexpr {1/0}"} m o
        \\interp delete $i
        \\string range [dict get $o -errorinfo] 0 [string first ")" [dict get $o -errorinfo]]
    )));
}

test "expr joins its words as Tcl does, and lookups, case, throw, upvar, and rename fail as in Tcl" {
    const script =
        \\set c expr
        \\set r {}
        \\catch {expr {} end-1 {}} m; lappend r [lindex [split $m \n] 1]
        \\catch {$c {} end-1 {}} m; lappend r [lindex [split $m \n] 1]
        \\foreach s {{lsort {} 78} {lsearch {} {1 2} 1} {subst {} x}} {
        \\    catch $s m; lappend r [string range $m 0 19]
        \\}
        \\catch {case a b {set x 1} c} m; lappend r $m
        \\catch {case b b {set x 1} c} m; lappend r $m
        \\catch {throw {} x} m o; lappend r [dict get $o -errorcode]
        \\catch {upvar 99 a b} m; lappend r $m
        \\catch {rename ::no_such x} m; lappend r $m
        \\join $r |
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings(
        \\in expression " end-1 ";|in expression "end-1";|ambiguous option "":|ambiguous option "":|ambiguous option "":|extra case pattern with no body|1|TCL OPERATION THROW BADEXCEPTION|bad level "99"|can't rename "::no_such": command doesn't exist
    , try it.str(try it.eval(script)));
}

test "an expr excerpt counts a NUL as two bytes, and proc arguments fail with the code of Tcl" {
    const script =
        \\set r {}
        \\catch {expr "1.5 9 3 9 a\0b\0c\0d\0e\0f\0g"} m
        \\lappend r [string map [list \0 0] [lindex [split $m \n] 1]]
        \\foreach a {{{}} {{a b c}} {a(1)} {::x}} {
        \\    catch {proc p $a {}} m o; lappend r [dict get $o -errorcode]
        \\}
        \\join $r |
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings(
        \\in expression "1.5 _@_9 3 9 a0b0c0d0e0f..."|TCL OPERATION PROC FORMALARGUMENTFORMAT|TCL OPERATION PROC FORMALARGUMENTFORMAT|TCL OPERATION PROC FORMALARGUMENTFORMAT|TCL OPERATION PROC FORMALARGUMENTFORMAT
    , try it.str(try it.eval(script)));
}

test "info frame: a method of oo::define has the line of its body, as a proc (ztcl#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const script =
        \\oo::class create C
        \\oo::define C {
        \\    method a {} {dict get [info frame 0] line}
        \\    method b {} {
        \\        dict get [info frame 0] line
        \\    }
        \\}
        \\oo::define C method c {} {dict get [info frame 0] line}
        \\set o [C new]
        \\list [$o a] [$o b] [$o c]
    ;
    try std.testing.expectEqualStrings("3 5 8", try it.str(try it.evalFile(script)));
}

test "info frame: interp eval of a literal word gives the child the place of the word (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script =
        \\interp create sub
        \\set r [list [interp eval sub {
        \\    dict get [info frame 0] line}]]
        \\interp debug sub -frame 1
        \\lappend r [interp eval sub {uplevel #0 {
        \\    dict get [info frame 0] line}}]
        \\interp delete sub
        \\set r
    ;
    try std.testing.expectEqualStrings("3 6", try it.str(try it.evalFile(script)));
}

test "info frame: the backslash-newlines of a literal of interp eval count in the child (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script =
        \\interp create sub
        \\proc t {} {
        \\    interp eval sub {
        \\        set a \
        \\            [dict get [info frame 0] line]
        \\    }
        \\}
        \\set r [list [t] [interp eval sub {
        \\    set b \
        \\        [dict get [info frame 0] line]}]]
        \\interp delete sub
        \\set r
    ;
    try std.testing.expectEqualStrings("5 10", try it.str(try it.evalFile(script)));
}
