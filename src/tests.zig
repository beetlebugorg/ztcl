//! Tests of the parser, the interpreter, `expr`, and the core commands.
//!
//! Each case is a script and the string form of its result. The results
//! are those of tclsh 8.6.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const testkit = @import("testkit.zig");
const tcl = @import("ztcl.zig");
const modules = @import("modules.zig");

test {
    _ = @import("json/tests.zig");
    _ = @import("cloud/sigv4.zig");
    _ = @import("cloud/xml.zig");
    _ = @import("cloud/xml_fuzz.zig");
    _ = @import("cloud/creds.zig");
    _ = @import("cloud/tarball.zig");
    if (@import("build_options").mod_wasmrt and @import("fsroot.zig").supported) _ = @import("wasmrt/tests.zig");
    _ = @import("text/tests.zig");
    _ = @import("crypto/tests.zig");
    _ = @import("tensor/tests.zig");
    _ = @import("tensor/value.zig");
    _ = @import("tensor/kernels.zig");
    if (@import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) _ = @import("typeset/root.zig");
    if (@import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm()) _ = @import("sqlite/sqlite.zig");
}

const Case = struct { []const u8, []const u8 };

/// Runs each script in a new interpreter and compares the result. An
/// expected text that starts with "!" is an error message.
fn check(cases: []const Case) !void {
    for (cases) |c| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.compute_limit = 10_000_000;
        var got: []const u8 = undefined;
        if (it.eval(c[0])) |v| {
            got = try it.str(v);
        } else |e| {
            if (e != error.TclError) return e;
            got = try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
        }
        std.testing.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("script: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "an error message of text pieces equals the one of std.fmt" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const a = it.alloc();
    const z: [:0]const u8 = "zero";
    const arr = "array";
    var buf: [4]u8 = "mut!".*;
    const m: []u8 = &buf;
    // A join (only {s} places and text), and two forms that keep std.fmt.
    _ = it.failCode("A B", "x {s} {{y}} \"{s}\" }}{s}{{ {s}", .{ "one", z, arr, m }) catch {};
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "x {s} {{y}} \"{s}\" }}{s}{{ {s}", .{ "one", z, arr, m }), it.result.str);
    try std.testing.expectEqualStrings("A B", it.error_code.str);
    _ = it.fail("{s}", .{""}) catch {};
    try std.testing.expectEqualStrings("", it.result.str);
    try std.testing.expectEqualStrings("NONE", it.error_code.str);
    _ = it.fail("n {d} {s}", .{ 42, "t" }) catch {};
    try std.testing.expectEqualStrings("n 42 t", it.result.str);
    _ = it.fail("plain {{}}", .{}) catch {};
    try std.testing.expectEqualStrings("plain {}", it.result.str);
}

test "the parser: words, quotes, and braces" {
    try check(&.{
        .{ "list a b c", "a b c" },
        .{ "list {a b} c", "{a b} c" },
        .{ "list \"a b\" c", "{a b} c" },
        .{ "set x 5; list \"x is $x\"", "{x is 5}" },
        .{ "set x 5; list {x is $x}", "{x is $x}" },
        .{ "list a{b}c", "a{b}c" },
        .{ "list {a {b c} d}", "{a {b c} d}" },
        .{ "llength {a {b c} d}", "3" },
        .{ "list {a\\}b}", "{a\\}b}" },
        .{ "list a;list b", "b" },
        .{ "list a\\ b", "{a b}" },
        .{ "list a \\\n   b", "a b" },
        .{ "set x {a\\\n    b}", "a b" },
        .{ "set x \"a\\\n    b\"", "a b" },
        .{ "list {a}b", "!extra characters after close-brace" },
        .{ "list \"a\"b", "!extra characters after close-quote" },
        .{ "list {a", "!missing close-brace" },
        .{ "list \"a", "!missing \"" },
        .{ "list [list a", "!missing close-bracket" },
        .{ "list a\"b\"c", "a\\\"b\\\"c" },
        .{ "", "" },
        .{ "  \n ; ;\n", "" },
    });
}

test "the parser: substitutions" {
    try check(&.{
        .{ "set a 1; set b $a$a", "11" },
        .{ "set a 1; set b ${a}x", "1x" },
        .{ "set a(k) v; set b $a(k)", "v" },
        .{ "set i k; set a(k) v; set b $a($i)", "v" },
        .{ "set {a(x y)} v; set i {x y}; set b $a($i)", "v" },
        .{ "set {a b} 3; set c ${a b}", "3" },
        .{ "set x [list a b][list c]", "a bc" },
        .{ "set x [set y 3; set z 4]", "4" },
        .{ "set x a[]b", "ab" },
        .{ "set x $", "$" },
        .{ "set x a$", "a$" },
        .{ "set x \"$ a\"", "$ a" },
        .{ "set x \\$a", "$a" },
        .{ "set x \\[a\\]", "[a]" },
        .{ "set x \\x41\\u0042\\103\\n", "ABC\n" },
        .{ "set x \\q", "q" },
        .{ "set x \"a [list b c] d\"", "a b c d" },
        .{ "set x \"[set y \"in]ner\"]\"", "in]ner" },
        .{ "set x {[not run]}", "[not run]" },
        .{ "set nope", "!can't read \"nope\": no such variable" },
        .{ "set x $nope", "!can't read \"nope\": no such variable" },
        .{ "namespace eval a {}; set a::b 4; set c $a::b", "4" },
    });
}

test "the parser: expansion and comments" {
    try check(&.{
        .{ "set l {a b c}; list {*}$l", "a b c" },
        .{ "set l {a b c}; llength [list {*}$l {*}$l x]", "7" },
        .{ "list {*}{a b} {*}[list c d]", "a b c d" },
        .{ "list {*}", "*" },
        .{ "set l {}; list {*}$l", "" },
        .{ "{*}{set x 9}", "9" },
        .{ "# a comment\nset x 1", "1" },
        .{ "set x 1 ;# a comment", "1" },
        .{ "set x #no", "#no" },
        .{ "# a comment \\\n continues\nset x 2", "2" },
        .{ "set x {\n# in braces\n}", "\n# in braces\n" },
    });
}

test "procedures and frames" {
    try check(&.{
        .{ "proc f {a b} {expr {$a + $b}}; f 1 2", "3" },
        .{ "proc f {a {b 10}} {expr {$a + $b}}; list [f 1] [f 1 2]", "11 3" },
        .{ "proc f {a args} {list $a $args}; list [f 1] [f 1 2 3]", "{1 {}} {1 {2 3}}" },
        .{ "proc f {a} {}; f", "!wrong # args: should be \"f a\"" },
        .{ "proc f {a {b 1} args} {}; f", "!wrong # args: should be \"f a ?b? ?arg ...?\"" },
        .{ "proc f {} {return 5; set x 1}; f", "5" },
        .{ "proc f {} {set x 1}; f; info exists x", "0" },
        .{ "set g 1; proc f {} {global g; incr g}; f; set g", "2" },
        .{ "set g 1; proc f {} {set ::g 7}; f; set g", "7" },
        .{ "proc f {name} {upvar $name v; set v 5}; f x; set x", "5" },
        .{ "proc f {name} {upvar 1 $name v; incr v}; set x 1; f x; set x", "2" },
        .{ "proc f {} {uplevel {set y 3}}; f; set y", "3" },
        .{ "proc f {} {uplevel 1 set y 4}; f; set y", "4" },
        .{ "proc f {} {g}; proc g {} {uplevel #0 {set z 5}}; f; set z", "5" },
        .{ "proc f {} {g}; proc g {} {info level}; f", "2" },
        .{ "proc f {a} {info level 0}; f 3", "f 3" },
        .{ "proc fact n {if {$n <= 1} {return 1}; expr {$n * [fact [expr {$n - 1}]]}}; fact 10", "3628800" },
        .{ "proc f {} {f}; f", "!too many nested evaluations (infinite loop?)" },
        .{ "nosuch 1", "!invalid command name \"nosuch\"" },
        .{ "proc f {} {return a}; rename f g; g", "a" },
        .{ "proc f {} {}; rename f {}; f", "!invalid command name \"f\"" },
        .{ "apply {{a b} {expr {$a * $b}}} 3 4", "12" },
        .{ "info args [proc f {a b} {}; list f]", "a b" },
    });
}

test "return codes" {
    try check(&.{
        .{ "catch {error boom} m; set m", "boom" },
        .{ "catch {error boom}", "1" },
        .{ "catch {set x 1}", "0" },
        .{ "catch {return 3}", "2" },
        .{ "catch {break}", "3" },
        .{ "catch {continue}", "4" },
        .{ "proc f {} {return -code error bad}; list [catch {f} m] $m", "1 bad" },
        .{ "proc f {} {return -code break}; set n 0; while 1 {incr n; f}; set n", "1" },
        .{ "proc f {} {return -code continue}; set n 0; foreach i {1 2 3} {f; incr n}; set n", "0" },
        .{ "proc f {} {return -code return x}; proc g {} {f; return y}; g", "x" },
        .{ "proc f {} {return -level 2 x}; proc g {} {f; return y}; g", "x" },
        .{ "proc f {} {break}; f", "!invoked \"break\" outside of a loop" },
        .{ "break", "!invoked \"break\" outside of a loop" },
        .{ "error msg", "!msg" },
        .{ "catch {return -code error x} m o; lrange $o 0 3", "-code 1 -level 1" },
        .{ "return 7; set x 1", "7" },
    });
}

test "expr: integers and doubles" {
    try check(&.{
        .{ "expr {1 + 2 * 3}", "7" },
        .{ "expr {(1 + 2) * 3}", "9" },
        .{ "expr {7 / 2}", "3" },
        .{ "expr {-7 / 2}", "-4" },
        .{ "expr {7 % 3}", "1" },
        .{ "expr {-7 % 3}", "2" },
        .{ "expr {7 % -3}", "-2" },
        .{ "expr {7 / 2.0}", "3.5" },
        .{ "expr {1 / 0}", "!divide by zero" },
        .{ "expr {1.0 / 0}", "Inf" },
        .{ "expr {2 ** 10}", "1024" },
        .{ "expr {2 ** 3 ** 2}", "512" },
        .{ "expr {-2 ** 2}", "4" },
        .{ "expr {2 ** -1}", "0" },
        .{ "expr {2.0 ** 0.5}", "1.4142135623730951" },
        .{ "expr {1 << 4 | 1}", "17" },
        .{ "expr {0xff & ~0x0f}", "240" },
        .{ "expr {5 ^ 1}", "4" },
        .{ "expr {1.0}", "1.0" },
        .{ "expr {0.1 + 0.2}", "0.30000000000000004" },
        .{ "expr {1e3}", "1000.0" },
        .{ "expr {3 * 1.5}", "4.5" },
        .{ "expr {10 / 4 * 4}", "8" },
        .{ "expr {1 < 2}", "1" },
        .{ "expr {2 <= 1}", "0" },
        .{ "expr {1 == 1.0}", "1" },
        .{ "expr {\"abc\" < \"abd\"}", "1" },
        .{ "expr {\"1\" == \"1.0\"}", "1" },
        .{ "expr {\"1\" eq \"1.0\"}", "0" },
        .{ "expr {\"a\" ne \"b\"}", "1" },
        .{ "expr {1 ? \"y\" : \"n\"}", "y" },
        .{ "expr {0 ? 1 : 0 ? 2 : 3}", "3" },
        .{ "expr {1 && 0 || 1}", "1" },
        .{ "expr {0 && [error no]}", "0" },
        .{ "expr {1 || [error no]}", "1" },
        .{ "expr {!0}", "1" },
        .{ "expr {!\"true\"}", "0" },
        .{ "expr {true && yes}", "1" },
        .{ "expr {off}", "off" },
        .{ "expr {\"0x10\"}", "16" },
        .{ "expr {3eq2}", "0" },
        .{ "expr {!\"a\"}", "!can't use non-numeric string as operand of \"!\"" },
        .{ "variable v 3; proc f {} {variable v; incr v}; f", "4" },
        .{ "array set a {}; catch {set a(k)} m; set m", "can't read \"a(k)\": no such element in array" },
        .{ "if 1 {set a 1} else {set a 2} extra", "!wrong # args: extra words after \"else\" clause in \"if\" command" },
        .{ "proc f {} {error boom}; catch {f}; set errorInfo", "boom\n    while executing\n\"error boom\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"" },
        .{ "catch {return -code error -errorcode X msg} r o; set o", "-errorcode X -code 1 -level 1" },
        .{ "catch {return -code error -errorcode X -errorinfo EI m} r o; set o", "-errorcode X -errorinfo EI -code 1 -level 1 -errorline 1" },
        .{ "catch {return -errorcode A -options {-errorcode B} -x 1 m} r o; set o", "-errorcode B -x 1 -code 0 -level 1" },
        .{ "catch {return -code return -level 2 m} r o; set o", "-code 0 -level 3" },
        .{ "list [catch {return -level 0 -code break foo} r] $r", "3 foo" },
        .{ "list [catch {set a 5; break} r] $r", "3 {}" },
        .{ "proc f {} {set s {error t}; catch $s; set ::errorInfo}; f", "t\n    while executing\n\"error t\"\n    invoked from within\n\"catch $s\"" },
        .{ "proc f {} {catch {error t}; set ::errorInfo}; f", "t\n    while executing\n\"error t\"" },
        .{ "set s {error t}; catch $s m; set errorInfo", "t\n    while executing\n\"error t\"" },
        .{ "set tcl_platform(platform)", "unix" },
        .{ "expr {2 in {1 2 3}}", "1" },
        .{ "expr {4 ni {1 2 3}}", "1" },
        .{ "set x 5; expr {$x * 2}", "10" },
        .{ "set x 5; expr $x*2", "10" },
        .{ "set x 5; expr $x * 2 + 1", "11" },
        .{ "set x \" 5 \"; expr {$x + 1}", "6" },
        .{ "set x 0x10; expr {$x + 1}", "17" },
        .{ "set x 0x10; list $x", "0x10" },
        .{ "expr {[llength {a b}] + 1}", "3" },
        .{ "expr {\"a\" + 1}", "!can't use non-numeric string as operand of \"+\"" },
        .{ "expr {1.5 % 2}", "!can't use floating-point value as operand of \"%\"" },
        .{ "expr {9223372036854775807 + 1}", "9223372036854775808" },
        .{ "expr {1 +}", "!missing operand at _@_\nin expression \"1 +_@_\"" },
    });
}

test "expr: math functions" {
    try check(&.{
        .{ "expr {abs(-3)}", "3" },
        .{ "expr {abs(-3.5)}", "3.5" },
        .{ "expr {int(3.9)}", "3" },
        .{ "expr {int(-3.9)}", "-3" },
        .{ "expr {round(2.5)}", "3" },
        .{ "expr {round(-2.5)}", "-3" },
        .{ "expr {double(3)}", "3.0" },
        .{ "expr {sqrt(16)}", "4.0" },
        .{ "expr {pow(2, 10)}", "1024.0" },
        .{ "expr {max(1, 5, 3)}", "5" },
        .{ "expr {min(1.5, 2)}", "1.5" },
        .{ "expr {floor(2.7)}", "2.0" },
        .{ "expr {ceil(2.1)}", "3.0" },
        .{ "expr {fmod(7, 3)}", "1.0" },
        .{ "expr {hypot(3, 4)}", "5.0" },
        .{ "expr {atan2(0, 1)}", "0.0" },
        .{ "expr {sin(0)}", "0.0" },
        .{ "expr {clamp(5, 0, 3)}", "3.0" },
        .{ "expr {lerp(0, 10, 0.5)}", "5.0" },
        .{ "expr {noise3(1, 2, 3)}", "0.0" },
        .{ "expr {foo(1)}", "!invalid command name \"tcl::mathfunc::foo\"" },
        .{ "expr {sqrt()}", "!not enough arguments for math function \"sqrt\"" },
        .{ "expr {sqrt(1, 2)}", "!too many arguments for math function \"sqrt\"" },
        // max and min take any count of arguments, as in tclsh (#1058).
        .{ "tcl::mathfunc::max {*}[lrepeat 300 1] 2", "2" },
        .{ "tcl::mathfunc::min {*}[lrepeat 300 1] 0", "0" },
        .{ "expr \"max([join [lrepeat 300 1] ,],5)\"", "5" },
        .{ "proc f {} { expr {max(1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63,64,65,66)} }; f", "66" },
        .{ "expr {srand(1) == srand(1)}", "1" },
    });
}

test "control flow" {
    try check(&.{
        .{ "if {1} {set x a} else {set x b}", "a" },
        .{ "if 0 {set x a} elseif 1 {set x c} else {set x b}", "c" },
        .{ "if {0} then {set x a} {set x b}", "b" },
        .{ "if 0 {set x a}", "" },
        .{ "set s 0; set i 0; while {$i < 5} {incr s $i; incr i}; set s", "10" },
        .{ "set s 0; for {set i 0} {$i < 5} {incr i} {if {$i == 3} continue; incr s $i}; set s", "7" },
        .{ "set s 0; for {set i 0} {$i < 5} {incr i} {if {$i == 3} break; incr s $i}; set s", "3" },
        .{ "set r {}; foreach x {a b c} {lappend r $x$x}; set r", "aa bb cc" },
        .{ "set r {}; foreach {x y} {1 2 3 4 5} {lappend r $x-$y}; set r", "1-2 3-4 5-" },
        .{ "set r {}; foreach x {1 2} y {a b c} {lappend r $x$y}; set r", "1a 2b c" },
        .{ "lmap x {1 2 3} {expr {$x * $x}}", "1 4 9" },
        .{ "lmap x {1 2 3 4} {if {$x % 2} continue; set x}", "2 4" },
        .{ "switch b {a {set r 1} b {set r 2} default {set r 3}}", "2" },
        .{ "switch z a {set r 1} default {set r 3}", "3" },
        .{ "switch a {a - b {set r ab} c {set r c}}", "ab" },
        .{ "switch -glob abc {a* {set r glob} default {set r no}}", "glob" },
        .{ "switch x {a {set r 1}}", "" },
        .{ "while 1 {}", "!compute limit reached" },
        .{ "catch {while 1 {}}", "!compute limit reached" },
        .{ "proc f {} {f2}; proc f2 {} {catch {while 1 {}}}; f", "!compute limit reached" },
    });
}

test "variables" {
    try check(&.{
        .{ "set x 1; incr x; incr x 10; incr x -2", "10" },
        .{ "incr fresh", "1" },
        .{ "set x a; incr x", "!expected integer but got \"a\"" },
        .{ "set x a; append x b c; set x", "abc" },
        .{ "append fresh a", "a" },
        // One value to an unset or empty variable is the value, with no
        // copy (ztcl#1641). A later append copies, so the value of the
        // other holder stays the same.
        .{ "set s [string repeat ab 3]; append t $s; append t X; append u $s; append u Y; list $s $t $u", "ababab abababX abababY" },
        .{ "set s [string repeat ab 3]; set e {}; append e $s; append e Q; list $s $e", "ababab abababQ" },
        .{ "proc p {s} {append out $s; append out X; set o2 {}; append o2 $s; append o2 Y; list $s $out $o2}; p [string repeat cd 3]", "cdcdcd cdcdcdX cdcdcdY" },
        .{ "proc p {} {append n 5; incr n; set n}; p", "6" },
        .{ "set x 1; unset x; info exists x", "0" },
        .{ "unset nope", "!can't unset \"nope\": no such variable" },
        .{ "unset -nocomplain nope", "" },
        .{ "set a(1) x; set a(2) y; array size a", "2" },
        .{ "set a(1) x; set a(2) y; array names a", "1 2" },
        .{ "array set a {k v k2 v2}; array get a", "k v k2 v2" },
        .{ "set a(1) x; set a", "!can't read \"a\": variable is array" },
        .{ "set a 1; set a(1) x", "!can't set \"a(1)\": variable isn't array" },
        .{ "set a(1) x; unset a(1); info exists a(1)", "0" },
        .{ "set a(1) x; incr a(n); incr a(n); set a(n)", "2" },
        .{ "set x 5; subst {x=$x [expr {$x + 1}] \\n}", "x=5 6 \n" },
    });
}

test "lists" {
    try check(&.{
        .{ "list", "" },
        .{ "list a {} c", "a {} c" },
        .{ "lindex {a b c} 1", "b" },
        .{ "lindex {a b c} end", "c" },
        .{ "lindex {a b c} end-1", "b" },
        .{ "lindex {a b c} 5", "" },
        .{ "lindex {a {b c} d} 1 1", "c" },
        .{ "lindex {a {b c} d} {1 0}", "b" },
        .{ "lindex {a b c}", "a b c" },
        .{ "llength {}", "0" },
        .{ "llength {a b {c d}}", "3" },
        .{ "llength \"a {b\"", "!unmatched open brace in list" },
        .{ "set l {}; lappend l a; lappend l {b c} d; set l", "a {b c} d" },
        .{ "set a [list 1 2]; set b $a; lappend a 3; lappend b 4; list $a $b", "{1 2 3} {1 2 4}" },
        .{ "lrange {a b c d e} 1 3", "b c d" },
        .{ "lrange {a b c d e} 3 end", "d e" },
        .{ "lrange {a b c} 2 1", "" },
        // The string of a list stays on the list for the next read, and
        // a write in place ends it (#1656).
        .{ "proc f1 {} { set l {a b c}; lappend l d; set s1 $l; string length $l; lset l 1 X; list [string length $l] $l $s1 }; f1", "7 {a X c d} {a b c d}" },
        .{ "proc f2 {} { set l {{a b} c}; string length $l; lset l 0 1 Z; set l }; f2", "{a Z} c" },
        .{ "proc f3 {} { set d {k 1 j 2}; dict set d k 5; string length $d; dict incr d k; dict set d j 9; set d }; f3", "k 6 j 9" },
        .{ "proc f4 {} { set d {a {b 1}}; dict set d a b 2; string length $d; dict set d a b 3; set d }; f4", "a {b 3}" },
        .{ "proc f5 {} { set l {}; foreach i {1 2 3} { lappend l $i; string length $l }; lappend l 4; list $l [string length $l] }; f5", "{1 2 3 4} 7" },
        // A long range is a view of the buffer: a later write to the
        // list or to the range changes only its own value.
        .{ "set l {}; for {set i 0} {$i < 200} {incr i} {lappend l $i}; set r [lrange $l 1 end-1]; lset l 5 x; lappend l y; list [llength $r] [lindex $r 4] [lindex $r end]", "198 5 198" },
        .{ "set l {}; for {set i 0} {$i < 200} {incr i} {lappend l $i}; set r [lrange $l 1 end-1]; lset r 0 x; lappend r y; list [lindex $l 1] [lindex $l end] [llength $l] [lrange $r 0 1] [lindex $r end]", "1 199 200 {x 2} y" },
        .{ "set l {}; for {set i 0} {$i < 200} {incr i} {lappend l $i}; set r [lrange $l 0 150]; lappend r z; lappend l w; list [lindex $r end] [lindex $l 151] [lindex $l end] [llength $r]", "z 151 w 152" },
        .{ "proc f {} { set l {}; for {set i 0} {$i < 300} {incr i} { lappend l $i }; set r [lrange $l 100 end]; lset l 150 q; dict set d k [lrange $r 0 end]; list [lindex $r 50] [llength [dict get $d k]] }; f", "150 200" },
        .{ "lsearch {a b c} b", "1" },
        .{ "lsearch {a b c} z", "-1" },
        .{ "lsearch -exact {a* b} a*", "0" },
        .{ "lsearch {abc bcd} b*", "1" },
        .{ "lsearch -all -inline {a1 b a2} a*", "a1 a2" },
        .{ "lsort {c a b}", "a b c" },
        .{ "lsort -integer {10 9 100}", "9 10 100" },
        .{ "lsort {10 9 100}", "10 100 9" },
        .{ "lsort -decreasing -real {1.5 10 2}", "10 2 1.5" },
        .{ "lsort -unique {b a b c a}", "a b c" },
        .{ "lsort -index 1 {{a 2} {b 1}}", "{b 1} {a 2}" },
        .{ "lreverse {a b c}", "c b a" },
        .{ "linsert {a b c} 1 x y", "a x y b c" },
        .{ "linsert {a b c} end x", "a b c x" },
        .{ "lreplace {a b c d} 1 2 x", "a x d" },
        .{ "lassign {1 2 3} a b; list $a $b", "1 2" },
        .{ "lrepeat 3 a b", "a b a b a b" },
        .{ "join {a b c} -", "a-b-c" },
        .{ "join {a {b c}}", "a b c" },
        .{ "split a,b,,c ,", "a b {} c" },
        .{ "split abc {}", "a b c" },
        .{ "split \\u00e9x {}", "\u{e9} x" },
        .{ "split a\\u00e9b\\u00e9c \\u00e9", "a b c" },
        .{ "llength [split a\\u4e00b {}]", "3" },
        .{ "split {a b}", "a b" },
        .{ "concat {a b} { c } {} d", "a b c d" },
        .{ "concat", "" },
        .{ "list [expr {1 + 1}] [expr {1.0}] x", "2 1.0 x" },
        .{ "lindex [list a\\{b] 0", "a{b" },
        .{ "list {} #a", "{} #a" },
        .{ "list #a", "{#a}" },
    });
}

test "dict" {
    try check(&.{
        .{ "dict create a 1 b 2", "a 1 b 2" },
        .{ "dict create a 1 b 2 a 3", "a 3 b 2" },
        .{ "dict get {a 1 b 2} b", "2" },
        .{ "dict get {a {x 1 y 2}} a y", "2" },
        .{ "dict get {a 1} z", "!key \"z\" not known in dictionary" },
        .{ "dict get {a 1 b}", "!missing value to go with key" },
        .{ "dict exists {a 1} a", "1" },
        .{ "dict exists {a 1} b", "0" },
        .{ "dict exists {a {x 1}} a x", "1" },
        .{ "dict set d a 1; dict set d b 2; dict set d a 3", "a 3 b 2" },
        .{ "dict set d a x 1; dict set d a y 2; set d", "a {x 1 y 2}" },
        .{ "set d {a 1 b 2}; dict unset d a; set d", "b 2" },
        .{ "dict keys {a 1 b 2 c 3}", "a b c" },
        .{ "dict keys {a 1 b 2 ab 3} a*", "a ab" },
        .{ "dict values {a 1 b 2}", "1 2" },
        .{ "dict size {a 1 b 2}", "2" },
        .{ "set r {}; dict for {k v} {a 1 b 2} {lappend r $k=$v}; set r", "a=1 b=2" },
        .{ "dict merge {a 1 b 2} {b 3 c 4}", "a 1 b 3 c 4" },
        .{ "dict incr d n; dict incr d n 5", "n 6" },
        .{ "dict lappend d k a; dict lappend d k b c", "k {a b c}" },
        .{ "dict append d k ab; dict append d k cd", "k abcd" },
    });
}

test "strings and format" {
    try check(&.{
        .{ "string length hello", "5" },
        .{ "string index hello 1", "e" },
        .{ "string index hello end", "o" },
        .{ "string range hello 1 3", "ell" },
        .{ "string range hello 3 end", "lo" },
        .{ "string equal a a", "1" },
        .{ "string equal -nocase A a", "1" },
        .{ "string compare a b", "-1" },
        .{ "string compare b a", "1" },
        .{ "string first l hello", "2" },
        .{ "string last l hello", "3" },
        .{ "string first z hello", "-1" },
        .{ "string map {a 1 b 2} abcab", "12c12" },
        .{ "string map {abc 1 ab 2 a 3 {} z} xxabcabxaxyzab", "xx12x3xyz2" },
        .{ "string map -nocase {a b} AaAa", "bbbb" },
        .{ "string map {longkeyhere 1 e 2} {short e}", "short 2" },
        .{ "string tolower ABC", "abc" },
        .{ "string toupper abc", "ABC" },
        .{ "string trim {  a b  }", "a b" },
        .{ "string trimleft xxaxx x", "axx" },
        .{ "string trimright xxaxx x", "xxa" },
        .{ "string repeat ab 3", "ababab" },
        .{ "string is integer 12", "1" },
        .{ "string is integer 1.2", "0" },
        .{ "string is integer {}", "1" },
        .{ "string is integer -strict {}", "0" },
        .{ "string is double 1.5e3", "1" },
        .{ "string is double abc", "0" },
        .{ "string match a*c abc", "1" },
        .{ "string match {a[0-9]} a5", "1" },
        .{ "string match a?c ac", "0" },
        .{ "string reverse abc", "cba" },
        .{ "string bogus", "!unknown or ambiguous subcommand \"bogus\": must be bytelength, cat, compare, equal, first, index, is, last, length, map, match, range, repeat, replace, reverse, tolower, totitle, toupper, trim, trimleft, trimright, wordend, or wordstart" },
        .{ "format %d 42", "42" },
        .{ "format %5d|%-5d| 42 42", "   42|42   |" },
        .{ "format %05d -42", "-0042" },
        .{ "format %+d 42", "+42" },
        .{ "format %x 255", "ff" },
        .{ "format %#X 255", "0XFF" },
        .{ "format %o 8", "10" },
        .{ "format %c 65", "A" },
        .{ "format %s%% a", "a%" },
        .{ "format %10s| a", "         a|" },
        .{ "format %.2s abcdef", "ab" },
        .{ "format %.2f 3.14159", "3.14" },
        .{ "format %f 1", "1.000000" },
        .{ "format %.2f 2.675", "2.67" },
        .{ "format %.0f|%.0f|%.0f 0.5 1.5 2.5", "0|2|2" },
        .{ "format %.1f|%.1f 0.25 0.35", "0.2|0.3" },
        .{ "format %.2f|%.1f 9.995 9.95", "9.99|9.9" },
        .{ "format %.0f|%.1f 9.5 0.95", "10|0.9" },
        .{ "format %.2f 1.005", "1.00" },
        // More digits than the shortest form has: the exact value (#211).
        .{ "format %.32e 0.1", "1.00000000000000005551115123125783e-01" },
        .{ "format %.32e 2.1869999999999995e-4", "2.18699999999999949128193232894546e-04" },
        .{ "format %.16e 0.1", "1.0000000000000001e-01" },
        .{ "format %.20f 0.1", "0.10000000000000000555" },
        .{ "format %.2f 1e23", "99999999999999991611392.00" },
        .{ "format %.25g 0.1", "0.1000000000000000055511151" },
        .{ "format %.25g 1e23", "99999999999999991611392" },
        .{ "format %.20G 1e-5", "1.0000000000000000818E-05" },
        .{ "format %.20f|%.20f 1e-30 0.5", "0.00000000000000000000|0.50000000000000000000" },
        .{ "string length [format %.300f 1.0]", "302" },
        .{ "format %8.3f| 2.5", "   2.500|" },
        .{ "format %e 12345.678", "1.234568e+04" },
        .{ "format %g 0.0001", "0.0001" },
        .{ "format %g 1234567", "1.23457e+06" },
        .{ "format %g 100", "100" },
        .{ "format %*d 4 7", "   7" },
        .{ "format %d a", "!expected integer but got \"a\"" },
        .{ "format %d", "!not enough arguments for all format specifiers" },
    });
}

fn collect(ctx: ?*anyopaque, bytes: []const u8) void {
    const list: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
    list.appendSlice(std.testing.allocator, bytes) catch {};
}

test "exec -ignorestderr: the error output of the program goes where puts stderr writes" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.output = .{ .ctx = &out, .write = collect };
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("0 out", try it.str(try it.eval("list [catch {exec -ignorestderr /bin/sh -c {echo oops >&2; echo out}} m] $m")));
    try std.testing.expectEqualStrings("oops\n", out.items);
}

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

test "no command reaches the outside world" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "open", "socket", "exec", "file", "clock", "source", "exit", "cd", "glob", "load", "after" }) |name| {
        try std.testing.expect(!it.commands.contains(name));
    }
}

test "deep nesting is an error and no crash" {
    const a = std.testing.allocator;
    var it: tcl.Interp = undefined;
    try it.init(a);
    defer it.deinit();
    const n = 100_000;
    const brackets = try a.alloc(u8, n);
    defer a.free(brackets);
    @memset(brackets, '[');
    try std.testing.expectError(error.TclError, it.eval(brackets));
    const parens = try std.fmt.allocPrint(a, "expr {{{s}}}", .{brackets});
    defer a.free(parens);
    @memset(parens[6 .. 6 + n], '(');
    try std.testing.expectError(error.TclError, it.eval(parens));
    @memset(parens[6 .. 6 + n], '-');
    try std.testing.expectError(error.TclError, it.eval(parens));
    // A long chain of operators makes a deep tree.
    var chain: std.ArrayList(u8) = .empty;
    defer chain.deinit(a);
    try chain.appendSlice(a, "expr {1");
    for (0..n) |_| try chain.appendSlice(a, "+1");
    try chain.append(a, '}');
    try std.testing.expectError(error.TclError, it.eval(chain.items));
    try std.testing.expectEqualStrings("the expression is too large", try it.str(it.result));
}

test "the compute limit stops a long script" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1000;
    try std.testing.expectError(error.TclError, it.eval("set i 0; while {1} {incr i}"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    // A higher compute limit lets the interpreter run again.
    it.compute_limit = 1000;
    const v = try it.eval("set i");
    try std.testing.expect(v.asInt().? > 100);
}

test "a loop body and a braced expr compile once" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc sum n {set s 0; for {set i 0} {$i < $n} {incr i} {set s [expr {$s + $i}]}; return $s}");
    _ = try it.eval("sum 10");
    const before = it.heap.bytes;
    const v = try it.eval("sum 20000");
    try std.testing.expectEqual(@as(?i64, 199990000), v.asInt());
    // 20 000 passes add no memory: the words of a command live on a
    // stack, and an integer needs no allocation.
    try std.testing.expect(it.heap.bytes - before < 64 * 1024);
}

test "try, throw, and the error code" {
    try check(&.{
        .{ "try {expr {1+1}}", "2" },
        .{ "try {error boom} on error {m} {list got $m}", "got boom" },
        .{ "try {throw {A B} oops} trap {A} {m o} {list $m [dict get $o -errorcode]}", "oops {A B}" },
        .{ "try {throw {A B} oops} trap {X} {m} {list no} trap {A B} {m} {list yes $m}", "yes oops" },
        .{ "try {throw {A B} oops} trap {X} {m} {list no}", "!oops" },
        .{ "set x 0; catch {try {error boom} finally {set x 1}}; set x", "1" },
        .{ "try {set a 1} on ok {v} {list ok $v} finally {set b 2}", "ok 1" },
        .{ "try {error a} on error {} - on break {} {list both}", "both" },
        .{ "proc p {} {try {return 7} finally {set z 1}}; p", "7" },
        // A catch in finally keeps the error state of a return in a handler.
        .{ "proc p {} {try {error boom} on error {m o} {return -code error -errorcode {A B} x} finally {catch {error z}}}; catch p m o; dict get $o -errorcode", "A B" },
        .{ "proc p {} {try {error boom} on error {m o} {return -code error -errorinfo I x} finally {catch {error z}}}; catch p m o; string range [dict get $o -errorinfo] 0 0", "I" },
        .{ "catch {throw {MY CODE} msg}; set errorCode", "MY CODE" },
        .{ "catch {error msg info {E 1}} m o; dict get $o -errorcode", "E 1" },
        .{ "catch {return -code error -errorcode {Q 2} m} m o; set o", "-errorcode {Q 2} -code 1 -level 1" },
        .{ "proc p {} {return -code error -errorcode {Q 2} m}; catch p; set errorCode", "Q 2" },
        .{ "catch {expr {1/0}}; set errorCode", "ARITH DIVZERO {divide by zero}" },
    });
}

test "the memory limit stops a script, and reset frees the script data" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.mem_limit = it.memUsed() + (1 << 20);
    try std.testing.expectError(error.TclError, it.eval("set s x; while {1} {catch {append s $s$s}}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try it.reset();
    const v = try it.eval("info exists s");
    try std.testing.expectEqual(@as(?i64, 0), v.asInt());
}

/// A child allocator that grows a block in place only when `in_place`
/// is true. Otherwise each growth is a copy to a new block.
const MoveAlloc = struct {
    child: std.mem.Allocator,
    in_place: bool,

    fn allocator(m: *MoveAlloc) std.mem.Allocator {
        return .{ .ptr = m, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        return m.child.rawAlloc(len, a, ra);
    }
    fn resize(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, n: usize, ra: usize) bool {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        if (n > mem.len and !m.in_place) return false;
        return m.child.rawResize(mem, a, n, ra);
    }
    fn remap(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        if (n > mem.len and !m.in_place) return null;
        return m.child.rawRemap(mem, a, n, ra);
    }
    fn free(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, ra: usize) void {
        const m: *MoveAlloc = @ptrCast(@alignCast(ctx));
        m.child.rawFree(mem, a, ra);
    }
};

/// The compute units, the memory count, and the peak of one run at the
/// memory limit `limit`, with the collector off.
fn moveRun(in_place: bool, limit: usize) ![3]usize {
    // On Linux, `page_allocator` grows a block with `mremap`.
    var m: MoveAlloc = .{ .child = std.heap.page_allocator, .in_place = in_place };
    var it: tcl.Interp = undefined;
    try it.init(m.allocator());
    defer it.deinit();
    it.gc_on = false;
    it.mem_limit = limit;
    it.compute_limit = 1_000_000;
    _ = it.eval("set n 1000; while 1 {set l [split [string repeat \"ab\\n\" $n] \\n]; incr n 1000}") catch {};
    return .{ 1_000_000 - @as(usize, @intCast(it.compute_limit)), it.memUsed(), it.counter.mem_peak };
}

test "the memory limit stops a script at the same point when the allocator grows a block in place or copies it" {
    // The JIT regions change the free addresses of the child allocator,
    // and so the growths that it does in place.
    var limit: usize = 200_000;
    while (limit < 1_000_000) : (limit += 997) {
        const a = try moveRun(true, limit);
        const b = try moveRun(false, limit);
        try std.testing.expectEqual(a, b);
    }
}

test "a request above twice the memory limit stops the script, and catch cannot catch it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.gc_on = false;
    it.mem_limit = 8 << 20;
    const r = it.eval("set n 0; catch {string length [string repeat x 64000000]}; incr n");
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(try it.getVarPlain("::errorInfo")));
    try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
    try std.testing.expect(!it.overLimit());
    const v = try it.eval("set n");
    try std.testing.expectEqual(@as(?i64, 0), v.asInt());
}

test "after a memory error, the next eval runs and the limit still holds" {
    // The bomb leaves `s` live above the limit. The next eval must run,
    // and a second bomb must stop at the hard cap.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.mem_limit = 16 << 20;
    it.compute_limit = 10_000_000;
    const bomb = "set s x; catch {while 1 {append s $s}}";
    try std.testing.expectError(error.TclError, it.eval(bomb));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.memUsed() > it.mem_limit);
    const v = try it.eval("set x 1; expr {$x+1}");
    try std.testing.expectEqual(@as(?i64, 2), v.asInt());
    try std.testing.expectError(error.TclError, it.eval(bomb));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
    // After `unset`, a collection brings the count below the limit, and
    // the limit applies again in the same eval. With only the hard cap,
    // the list grows to about 320 strings.
    try std.testing.expectError(error.TclError, it.eval("unset s; set l {}; while 1 {lappend l [string repeat x 100000]}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    const n = (try it.eval("llength $l")).asInt().?;
    try std.testing.expect(n > 100 and n * 100000 < 16 << 20);
    try std.testing.expectEqual(@as(?i64, 3), (try it.eval("unset l; expr {1+2}")).asInt());
}

test "lset, lsort options, and binary" {
    try check(&.{
        .{ "set l {a b c}; lset l 1 x", "a x c" },
        .{ "set l {a {b c} d}; lset l 1 0 x", "a {x c} d" },
        .{ "set l {a {b c} d}; lset l {1 end} x", "a {b x} d" },
        .{ "set l {a b}; lset l 2 c", "a b c" },
        .{ "set l {a b}; lset l 5 c", "!list index out of range" },
        .{ "set l {a b}; lset l z", "z" },
        .{ "lsort -stride 2 {b 2 a 1 c 3}", "a 1 b 2 c 3" },
        .{ "lsort -stride 2 -index 1 -integer {b 20 a 100 c 3}", "c 3 b 20 a 100" },
        .{ "lsort -stride 2 -indices {b 2 a 1 c 3}", "2 3 0 1 4 5" },
        .{ "lsort -stride 2 -indices -index 1 -integer {a 2 b 1 c 2}", "2 3 0 1 4 5" },
        .{ "lsort -real {1.0 NaN 0.0}", "!floating point value is Not a Number" },
        .{ "lsort -real {NaN}", "!floating point value is Not a Number" },
        .{ "lsort -nocase -ascii {a2 y -2 1.5 B A}", "-2 1.5 A a2 B y" },
        .{ "lsort -index {0 1} {{{a 2}} {{b 1}}}", "{{b 1}} {{a 2}}" },
        .{ "lsort -command {apply {{a b} {expr {$a - $b}}}} {3 1 2}", "1 2 3" },
        .{ "lsort -dictionary {a10 a2 A3 a1}", "a1 a2 A3 a10" },
        .{ "lsort -indices {c a b}", "1 2 0" },
        .{ "binary scan [binary format i 258] c* b; set b", "2 1 0 0" },
        .{ "binary scan [binary format d 1.5] d x; set x", "1.5" },
        .{ "binary scan \\xff\\x01 cuc a b; list $a $b", "255 1" },
        .{ "binary scan [binary format a3S ab 513] a3H4 s h; list $s $h", "ab\x00 0201" },
        .{ "string length [binary format w 1]", "8" },
    });
}

test "byte arrays: the string form, the compares, and the string commands" {
    try check(&.{
        .{ "set b [binary format c* {0 65 200 255}]; string length $b", "4" },
        .{ "set b [binary format c* {65 200}]; string bytelength $b", "3" },
        .{ "set b [binary format c* {65 200}]; expr {$b eq \"A\\u00c8\"}", "1" },
        .{ "set b [binary format c* {65 200}]; string equal $b A\\u00c8", "1" },
        .{ "set b [binary format c* {65 200}]; string compare $b [binary format c* {65 201}]", "-1" },
        .{ "set b [binary format c* {200 65}]; string compare -length 1 $b [binary format c* {200 66}]", "0" },
        .{ "set b [binary format c* {200 65 66}]; scan [string index $b 0] %c", "200" },
        .{ "set b [binary format c* {200 65 66}]; string range $b 1 end", "AB" },
        .{ "set b [binary format c* {200 65}]; scan [string range $b 0 0] %c", "200" },
        .{ "set b [binary format c* {200 65}]; string length [string repeat $b 3]", "6" },
        .{ "set b [binary format c* {200 65}]; string length [string cat $b $b]", "4" },
        .{ "set b [binary format c 200]; append b \\u4e00; list [string length $b] [scan [string index $b 1] %c]", "2 19968" },
        .{ "set b [binary format a* {a b c}]; lindex $b 1", "b" },
        .{ "set b [binary format a* 42]; expr {$b + 1}", "43" },
        .{ "set b [binary format c* {200}]; dict set d $b 1; dict get $d \\u00c8", "1" },
        .{ "binary encode base64 [binary decode base64 AP8=]", "AP8=" },
        .{ "string length [binary encode base64 [binary format x300]]", "400" },
        .{ "set e [binary encode base64 -maxlen 4 -wrapchar \\u00e9 abcdef]; string length $e", "9" },
        .{ "binary scan [binary decode hex 41c8] a* x; scan [string index $x 1] %c", "200" },
        .{ "set b {}; for {set i 0} {$i < 300} {incr i} {append b [binary format s $i]}; binary scan $b s* l; list [string length $b] [lindex $l end]", "600 299" },
        .{ "set b [binary format c 200]; append b [binary format c 65] [binary format c 201]; binary encode hex $b", "c841c9" },
        .{ "set b [binary format c 200]; append b x; binary encode hex $b", "c878" },
    });
}

test "regexp, regsub, and the -regexp options" {
    try check(&.{
        .{ "regexp {a+b} xaaab", "1" },
        // A sequence with zero repeats at the end of the input (an old underflow).
        .{ "regexp {a.{0,5}b{0,3}} a", "1" },
        .{ "regexp {^a+b$} xaaab", "0" },
        .{ "regexp {(\\d+)-(\\d+)} {tel 555-1234 x} all a b; list $all $a $b", "555-1234 555 1234" },
        .{ "regexp -inline {([a-z]+)(\\d)?} abc", "abc abc {}" },
        .{ "regexp -all -inline {\\w+} {one two  three}", "one two three" },
        .{ "regexp -all {a} banana", "3" },
        // The scan to the first candidate of a match.
        .{ "regexp -all -indices -inline {(fox|dog) \\d} {a fox 1 b dog 2 fox}", "{2 6} {2 4} {10 14} {10 12}" },
        .{ "regexp -inline -indices -nocase {B+} \\u00e9\\u00e9abbb", "{3 5}" },
        .{ "regexp -inline -indices {\\u65e5} xx\\u00e9\\u65e5", "{3 3}" },
        .{ "regexp -inline -start 3 -indices {a*b} aabxab", "{4 5}" },
        // The lazy DFA: threads of more than one start, a character
        // above 255, and a match after many cached steps.
        .{ "regexp -all -inline {[a-z]+ps} {the jumps cups x}", "jumps cups" },
        .{ "regexp -indices {ab*c|bd} abbbbd m; set m", "4 5" },
        .{ "regexp -inline -indices {x[ab]*y} xaxbby", "{2 5}" },
        .{ "regexp -inline -indices {a[^ ]*s} \"a\\u00e9 b a\\u00e9\\u00e9s\"", "{5 8}" },
        .{ "regsub -all {o[^ ]*s} {foos boots so} <&>", "f<oos> b<oots> so" },
        .{ "regexp -indices {an+} banana m; set m", "1 2" },
        .{ "regexp -nocase {HELLO} {say hello}", "1" },
        .{ "regexp {a|ab} ab m; set m", "ab" },
        .{ "regexp {x*?y} xxy m; set m", "xxy" },
        .{ "regexp {a{2,3}} aaaa m; set m", "aaa" },
        .{ "regexp {[[:digit:]]+} ab123 m; set m", "123" },
        .{ "regexp {(a)\\1} xaa", "1" },
        .{ "regexp {\\mfoo\\M} {a foo b}", "1" },
        .{ "regexp {(a*)*b} aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaac", "0" },
        .{ "regexp {(} x", "!couldn't compile regular expression pattern: parentheses () not balanced" },
        .{ "regsub -all {a} banana A", "bAnAnA" },
        // An empty match at the end of the text, and a start index at
        // the end or after it, as in Tcl.
        .{ "regexp -start 2 {a*} {}", "1" },
        .{ "regexp -inline -indices -start 2 {a*} a", "{2 1}" },
        .{ "regexp -nocase -start 1 {^.*$} \"\\n\"", "1" },
        .{ "regsub -all {^.*$} \"\\n\" <&>", "<\n><>" },
        .{ "regexp -all -inline -indices ^ \"\\na\"", "{0 -1} {1 0}" },
        .{ "regexp -start 1 ^ ab", "0" },
        .{ "regexp -start 2 ^ a", "0" },
        .{ "regsub -start 2 {a*} a <&>", "a" },
        .{ "regexp -start 1 {\\mb} ab", "1" },
        // A group in a lookahead has no capture and no number.
        .{ "regexp -inline {(a)(?=(b))} ab", "a a" },
        .{ "regexp -inline {(a)(?=(b)(c))(.)} abc", "ab a b" },
        .{ "regexp -inline {(a)(?!(x))(b)} ab", "ab a b" },
        .{ "regexp -inline {(?=(a(b)))(a)} ab", "a a" },
        .{ "lindex [regexp -about {(a)(?=(b))}] 0", "1" },
        .{ "regsub {(a)(?=(b))} ab {[\\1|\\2]}", "[a|]b" },
        .{ "catch {regexp {(a)(?=(b))\\2} ab} m; string match {*invalid backreference number} $m", "1" },
        // A lookahead adds no text to the match.
        .{ "regexp -inline {x(?=a)} xa", "x" },
        .{ "regexp -inline -indices {(?=a)} a", "{0 -1}" },
        .{ "regexp -inline {x(?!a)} xaxb", "x" },
        .{ "regexp -inline -indices {x(?!a)} xaxb", "{2 2}" },
        .{ "regsub -all {\\w+(?=,)} {a,b,c} <&>", "<a>,<b>,c" },
        .{ "regexp -inline {(?=a(?=b))a} ab", "a" },
        .{ "regsub {(\\w+) (\\w+)} {hello world} {\\2 \\1}", "world hello" },
        .{ "regsub -all {\\s+} {a  b   c} { } v; set v", "a b c" },
        .{ "regsub -all {x*} abc -", "-a-b-c-" },
        .{ "regsub -all {b} abc {[&]}", "a[b]c" },
        .{ "switch -regexp abc {^x {list no} {b+} {list yes}}", "yes" },
        .{ "switch -regexp -matchvar m abc {{a(b)c} {set m}}", "abc b" },
        .{ "lsearch -regexp {foo bar baz} {^b}", "1" },
        .{ "lsearch -all -inline -regexp {foo bar baz} {^b}", "bar baz" },
        .{ "lsearch -index 1 -exact {{a 1} {b 2}} 2", "1" },
        .{ "lsearch -start 2 {a b a b} a", "2" },
        .{ "lsearch -sorted -integer {1 3 5 7} 5", "2" },
        .{ "lsearch -bisect -integer {1 3 5 7} 4", "1" },
        // A search by halves gives the index of tclsh 9.1.0 also on a
        // list out of order (ztcl#1642).
        .{ "set L {}; for {set i 0} {$i < 200} {incr i} {lappend L $i}; lsearch -sorted $L 100", "-1" },
        .{ "lsearch -sorted -integer {1 1 1 2 2 2} 2", "3" },
        .{ "lsearch -bisect -integer {1 1 1 2 2 2} 1", "2" },
        .{ "lsearch -ascii -bisect {9 6 3 2 2 14 12 1 1 1} 14", "-1" },
        .{ "lsearch -real -bisect -start 2 {2 7 8 14 9 2 4 5 1 9 8} 0", "1" },
        .{ "lsearch -dictionary -bisect {8 1 2 3 14 4 6 7 12 13 6} 8", "7" },
        .{ "lsearch -integer -sorted -decreasing -inline {9 7 5 3} 5", "5" },
        .{ "lsearch -bisect -start 5 {5} 2", "-1" },
        .{ "lsearch -sorted -inline -start 9 {1 2} 2", "" },
        .{ "lsearch -nocase -exact {A B} b", "1" },
    });
}

test "namespaces" {
    try check(&.{
        .{ "namespace current", "::" },
        .{ "namespace eval foo {namespace current}", "::foo" },
        .{ "namespace eval foo {namespace eval bar {namespace current}}", "::foo::bar" },
        .{ "namespace eval foo {proc f {} {return [namespace current]}}; foo::f", "::foo" },
        .{ "namespace eval foo {proc f {} {return 1}; proc g {} {f}}; ::foo::g", "1" },
        .{ "namespace eval foo {variable n 5; proc get {} {variable n; return $n}}; list [foo::get] $foo::n $::foo::n", "5 5 5" },
        .{ "namespace eval foo {set count 0; proc bump {} {variable count; incr count}; bump; bump; set count}", "2" },
        .{ "namespace eval foo {set x 1}; set ::foo::x", "1" },
        .{ "set g 7; namespace eval foo {set g}", "7" },
        .{ "namespace eval foo {variable v 3}; info exists v", "0" },
        .{ "proc f {} {return global}; namespace eval foo {proc f {} {return inner}; proc call {} {f}}; list [f] [foo::call]", "global inner" },
        .{ "namespace eval a::b {proc f {} {return ab}}; list [a::b::f] [namespace children ::a] [namespace parent ::a::b]", "ab ::a::b ::a" },
        .{ "namespace eval foo {namespace export f; proc f {} {return 1}; proc g {} {}}; namespace import foo::*; list [f] [catch g]", "1 1" },
        // A proc of the name of an imported command replaces the command
        // of each import, and its delete deletes them.
        .{ "namespace eval a {namespace export f; proc f {} {return old}}; namespace eval b {namespace import ::a::f}; proc ::a::f {} {return new}; list [b::f] [namespace origin b::f]", "new ::a::f" },
        .{ "namespace eval a {namespace export f; proc f {} {return old}}; namespace eval b {namespace import ::a::f}; proc ::a::f {} {}; rename ::a::f {}; info commands ::b::f", "" },
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace import ::a::f}; proc b::f {} {return b}; list [a::f] [b::f]", "a b" },
        // An import of an import follows the import in the middle: its
        // forget, its delete, and the delete of its namespace (ztcl#1471).
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace eval b {namespace forget ::a::f}; list [info commands ::b::f] [info commands ::c::f] [a::f]", "{} {} a" },
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace import ::b::f; namespace forget ::b::f; list [info commands ::f] [b::f]", "{} a" },
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace import ::c::f; rename b::f {}; list [info commands ::c::f] [info commands ::f] [a::f]", "{} {} a" },
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace delete b; list [info commands ::c::f] [a::f]", "{} a" },
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace delete a; list [info commands ::b::f] [info commands ::c::f]", "{} {}" },
        // A renamed import keeps the imports that came from it.
        .{ "namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; rename b::f b::g; rename b::g {}; info commands ::c::f", "" },
        .{ "namespace eval e {namespace export a b; proc a {x} {return a$x}; proc b {} {return b}; proc hid {} {}; namespace ensemble create}; list [e a 1] [e b]", "a1 b" },
        .{ "namespace eval e {namespace export a b; proc a {} {}; proc b {} {}; namespace ensemble create}; e zz", "!unknown or ambiguous subcommand \"zz\": must be a, or b" },
        .{ "namespace eval e {proc impl {x} {return i$x}; namespace ensemble create -map {go impl}}; e go 5", "i5" },
        .{ "namespace eval e {proc f {} {}; namespace ensemble create -map {x f y {f 1} z ::g}}; namespace ensemble configure e -map", "x ::e::f y {::e::f 1} z ::g" },
        .{ "namespace eval a {proc f {} {}}; set r {}; trace add command a::f delete {apply {{o n op} {lappend ::r $o $op}}}; namespace delete a; set r", "::a::f delete" },
        .{ "namespace eval e {proc one {} {return 1}; namespace ensemble create -command ::ee -subcommands {one}}; list [ee one] [namespace ensemble exists ee] [namespace ensemble exists set]", "1 1 0" },
        .{ "namespace eval foo {proc f {} {return 1}}; namespace delete foo; list [namespace exists foo] [catch {foo::f}]", "0 1" },
        .{ "list [namespace qualifiers ::a::b::c] [namespace tail ::a::b::c] [namespace tail x]", "::a::b c x" },
        .{ "namespace eval foo {proc f {} {return 1}}; namespace which foo::f", "::foo::f" },
        .{ "namespace eval foo {variable x 9}; proc p {} {namespace upvar ::foo x y; return $y}; p", "9" },
        .{ "namespace eval foo {namespace code {set z}}", "::namespace inscope ::foo {set z}" },
        .{ "namespace eval ::foo::bar {}; proc ::foo::bar::f {} {return [namespace current]}; foo::bar::f", "::foo::bar" },
        // ztcl#977: the behavior of tclsh 8.6 and 9.1.
        .{ "proc ::nons::p {} {}", "!can't create procedure \"::nons::p\": unknown namespace" },
        .{ "catch {proc nons::p {} {}} m o; dict get $o -errorcode", "TCL VALUE COMMAND" },
        .{ "proc rp {} {namespace current}; namespace eval nn {}; rename rp nn::rp; nn::rp", "::nn" },
        .{ "catch {return -level 0 -foo 1 x} m o; set o", "-foo 1 -code 0 -level 0" },
        .{ "proc rf {} {return -foo 1 x}; catch rf m o; set o", "-foo 1 -code 0 -level 0" },
        .{ "catch {return -code error -foo 1 x} m o; set o", "-foo 1 -code 1 -level 1 -errorcode NONE" },
        .{ "return -options {a 1 b} x", "!expected dict but got \"a 1 b\"" },
        .{ "return -options x -level 0", "!bad -options value: expected dictionary but got \"x\"" },
        .{ "namespace eval d1 {}; catch {namespace delete d1 nope}; namespace exists d1", "1" },
        .{ "catch {namespace delete nope} m o; dict get $o -errorcode", "TCL LOOKUP NAMESPACE nope" },
        .{ "namespace upvar ::nope x y", "!namespace \"::nope\" not found" },
        .{ "namespace eval x {namespace children nope}", "!namespace \"nope\" not found in \"::x\"" },
        .{ "namespace eval e2 {proc x {} {}; namespace ensemble create}; namespace ensemble configure e2 -namespace ::", "!option -namespace is read-only" },
        .{ "namespace ensemble create -command ee -namespace ::", "!bad option \"-namespace\": must be -command, -map, -parameters, -prefixes, -subcommands, or -unknown" },
        .{ "namespace eval e1 {proc sub {} {return e1}; namespace ensemble create -map {s sub}}; proc ::sub {} {return g}; set a [e1 s]; namespace ensemble configure e1 -map {s sub}; list $a [e1 s]", "e1 g" },
        .{ "proc g1 {} {global a(b)}; g1", "!bad variable name \"a(b)\": can't create a scalar variable that looks like an array element" },
        .{ "proc g7 {} {global ::nope::x}; g7", "!can't access \"::nope::x\": parent namespace doesn't exist" },
        .{ "namespace eval vv {variable a(b)}", "!can't define \"a(b)\": name refers to an element in an array" },
        .{ "proc pp {} {upvar 1 x y(z)}; pp", "!bad variable name \"y(z)\": can't create a scalar variable that looks like an array element" },
        .{ "namespace eval vn {variable}", "" },
        .{ "set tv 1; trace add variable tv {write unset} list; trace vinfo tv", "{wu list}" },
        .{ "set tv 1; trace add variable tv write list; trace vdelete tv w list; trace info variable tv", "" },
        .{ "array set a {}; catch {unset a(q)} m o; list $m [dict get $o -errorcode]", "{can't unset \"a(q)\": no such element in array} {TCL LOOKUP ELEMENT q}" },
        .{ "set s 1; catch {unset s(q)} m o; list $m [dict get $o -errorcode]", "{can't unset \"s(q)\": variable isn't array} {TCL LOOKUP VARNAME s}" },
        .{ "proc u1 {} {unset x}; catch u1 m o; dict get $o -errorcode", "TCL UNSET VARNAME" },
        .{ "catch {upvar 99 x y} m o; dict get $o -errorcode", "TCL LOOKUP LEVEL 99" },
        .{ "catch {rename set puts} m o; dict get $o -errorcode", "TCL OPERATION RENAME TARGET_EXISTS" },
        .{ "catch {rename nosuch x} m o; dict get $o -errorcode", "TCL LOOKUP COMMAND nosuch" },
        .{ "proc ::gf {} {return gf}; namespace export gf; namespace eval gg {namespace import ::gf; gf}", "gf" },
        .{ "namespace eval foo {proc f {} {return 1}}; rename foo::f foo::g; foo::g", "1" },
    });
}

test "a glob match has a bounded time" {
    try check(&.{
        .{ "string match {*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b} [string repeat a 4000]", "0" },
        .{ "string match {a*b*c} axxbyyc", "1" },
        .{ "string match {a*b*c} axxbyy", "0" },
        .{ "string match {*[0-9]?x} ab12x", "1" },
        .{ "string match {a\\*b} a*b", "1" },
        .{ "string match -nocase {A*Z} abcz", "1" },
        .{ "string match {} {}", "1" },
        .{ "string match {*} {}", "1" },
        .{ "string match {a*} b", "0" },
    });
}

test "string commands count characters" {
    try check(&.{
        .{ "string length caf\\u00e9", "4" },
        .{ "string length \\u65e5\\u672c\\u8a9e", "3" },
        .{ "string index \\u65e5\\u672c\\u8a9e 1", "\u{672c}" },
        .{ "string index \\u65e5\\u672c\\u8a9e end", "\u{8a9e}" },
        .{ "string range a\\u00e9b\\u00e9c 1 3", "\u{e9}b\u{e9}" },
        .{ "string reverse a\\u00e9b", "b\u{e9}a" },
        .{ "string first b \\u00e9\\u00e9b", "2" },
        .{ "string last b \\u00e9b\\u00e9b", "3" },
        .{ "string replace \\u00e9\\u00e9\\u00e9 1 1 x", "\u{e9}x\u{e9}" },
        // An empty string: only a negative first index with a last index
        // of 0 or more inserts the text (ztcl#1236).
        .{ "list [string replace {} 0 0 A] [string replace {} -1 0 A] [string replace {} -5 3 A] [string replace {} 0 -1 A] [string replace {} -1 end A] [string replace abc 3 3 A]", "{} A A {} {} abc" },
        .{ "string first b \\u00e9b\\u00e9b 2", "3" },
        .{ "string length abc", "3" },
    });
}

test "the count cache of long strings stays true" {
    try check(&.{
        // A long string with one non-ASCII character, read two times.
        .{ "set s [string repeat abcd 100]\\u00e9; list [string length $s] [string index $s end] [string length $s] [string index $s 399]", "401 \u{e9} 401 d" },
        // An append that grows the buffer in place gives a new length.
        .{ "set s [string repeat x 300]; set n [string length $s]; append s \\u00e9\\u00e9; list $n [string length $s] [string index $s 301]", "300 302 \u{e9}" },
        // A prefix of a counted string has its own count.
        .{ "set a [string repeat ab 200]; string length $a; set a [string range $a 0 397]\\u00e9; list [string length $a] [string bytelength $a]", "399 400" },
    });
}

test "eval of a list value runs its words" {
    try check(&.{
        .{ "eval [list]", "" },
        .{ "set x [list set y {$z}]; eval $x; set y", "$z" },
        .{ "set l [list lset l 0 X]; eval $l; set l", "X l 0 X" },
        .{ "proc f {} {eval [list error boom]}; catch f; set errorInfo", "boom\n    while executing\n\"error boom\"\n    (\"eval\" body line 1)\n    invoked from within\n\"eval [list error boom]\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"" },
        .{ "proc d n {if {$n > 0} {eval [list d [expr {$n - 1}]]} else {info level}}; d 4", "5" },
        .{ "catch {eval [list nosuch a]} m; set m", "invalid command name \"nosuch\"" },
    });
}

test "binary scan takes a count past the end of the value" {
    // As Tcl (binary-37.10 to 37.13): the field gets no variable, and
    // binary format keeps its limit, since it makes the bytes.
    try check(&.{
        .{ "binary scan x a2147483647 r", "0" },
        .{ "binary scan x a4294967296 r", "0" },
        .{ "binary scan x a18446744073709551616 r", "0" },
        .{ "binary scan abcdefgh c100000000 r", "0" },
        .{ "binary scan ab a1a99999999999 p q; set p", "a" },
        .{ "binary format a99999999999 x", "!the count of a binary field is too large" },
    });
}

test "more dict subcommands and binary encode" {
    try check(&.{
        .{ "dict remove {a 1 b 2 c 3} b z", "a 1 c 3" },
        .{ "dict replace {a 1 b 2} b 5 c 6", "a 1 b 5 c 6" },
        .{ "dict map {k v} {a 1 b 2} {expr {$v * 10}}", "a 10 b 20" },
        .{ "dict filter {a 1 b 2 ab 3} key a*", "a 1 ab 3" },
        .{ "dict filter {a 1 b 2 c 1} value 1", "a 1 c 1" },
        .{ "dict filter {a 1 b 2 c 3} script {k v} {expr {$v > 1}}", "b 2 c 3" },
        .{ "set d {a 1 b 2}; dict update d a x b y {incr x 10; unset y}; set d", "a 11" },
        .{ "set d {a 1 b 2}; dict with d {incr a; set b 9}; set d", "a 2 b 9" },
        .{ "set d {p {a 1}}; dict with d p {incr a 4}; set d", "p {a 5}" },
        .{ "binary encode hex abc", "616263" },
        .{ "binary decode hex 616263", "abc" },
        .{ "binary encode base64 {hello world}", "aGVsbG8gd29ybGQ=" },
        .{ "binary decode base64 aGVsbG8gd29ybGQ=", "hello world" },
        // With no -strict, a character outside the alphabet is skipped,
        // and padding ends the data, as in Tcl.
        .{ "binary decode base64 !YWJj", "abc" },
        .{ "binary decode base64 \\x80YWJj", "abc" },
        .{ "binary decode base64 YQ===", "a" },
        .{ "binary decode base64 YWJjY=FiYw==", "abc" },
        .{ "binary decode base64 =Q", "\x01" },
        .{ "catch {binary decode base64 -strict =YWJj} m; set m", "invalid base64 character \"=\" at position 0" },
        .{ "catch {binary decode base64 -strict YQ==YQ} m; set m", "invalid base64 character \"=\" at position 3" },
        .{ "binary decode hex -strict 414", "A" },
        .{ "catch {binary decode hex {4 !}} m; set m", "invalid hexadecimal digit \"!\" at position 2" },
        .{ "binary encode base64 -maxlen 4 abcdef", "YWJj\nZGVm" },
        .{ "binary decode hex 6g", "!invalid hexadecimal digit \"g\" at position 1" },
    });
}

test "info default and info args in a namespace" {
    try check(&.{
        .{ "proc p {a {b 5}} {}; list [info default p b v] $v [info default p a w] $w", "1 5 0 {}" },
        .{ "namespace eval n {proc q {x y} {}}; info args n::q", "x y" },
    });
}

test "return codes above 4" {
    try check(&.{
        .{ "proc p {} {return -code 5 hi}; list [catch p m] $m", "5 hi" },
        .{ "proc p {} {return -code 7 x}; try {p} on 7 {m} {list seven $m}", "seven x" },
        .{ "proc p {} {return -code 5 hi}; p", "!command returned bad code: 5" },
        .{ "catch {return -code 6 v} m o; set o", "-code 6 -level 1" },
    });
}

test "dict keys: integers and strings together" {
    try check(&.{
        .{ "dict get [list 1 a x b [expr {1+1}] c] [expr {4-2}]", "c" },
        .{ "dict get [list 1 a x b [expr {1+1}] c] 2", "c" },
        .{ "dict exists [list [expr {5}] a] 05", "0" },
    });
}

test "scan" {
    try check(&.{
        .{ "scan {12 abc 3.5} {%d %s %f} a b c; list $a $b $c", "12 abc 3.5" },
        .{ "scan {12 abc 3.5} {%d %s %f}", "12 abc 3.5" },
        .{ "scan ff %x", "255" },
        .{ "scan 0x1A %i", "26" },
        .{ "scan A %c", "65" },
        .{ "scan \\uDCDC %c", "56540" },
        .{ "scan [format %c 0xD800] %c", "55296" },
        .{ "scan \\uD83D\\uDE02 %c", "128514" },
        .{ "string length \\uD83Dx", "2" },
        .{ "string toupper \\U10428", "\u{10400}" },
        .{ "scan {} a%d x", "-1" },
        .{ "scan + %i x", "-1" },
        .{ "scan 0x %i%s", "0 x" },
        .{ "scan {0b10 0b101} {%i%s %b}", "0 b10 5" },
        .{ "scan 99999999999999999999 %d", "9223372036854775807" },
        .{ "scan 1ffffffffffffffff %llx", "36893488147419103231" },
        .{ "scan -1 %u", "18446744073709551615" },
        .{ "scan 5 %llu", "!unsigned bignum scans are invalid" },
        .{ "scan -Inf %g", "-Inf" },
        .{ "scan abc {bogus%1$c%5$c}", "{} {} {} {} {}" },
        .{ "scan {x=42;} {x=%d;} v; set v", "42" },
        .{ "scan abc123 {%[a-z]%d} w n; list $w $n", "abc 123" },
        .{ "scan 12345 %2d%3d a b; list $a $b", "12 345" },
        .{ "scan {} %d v", "-1" },
        .{ "scan abc %d v", "0" },
        .{ "scan {1 2} {%*d %d}", "2" },
        .{ "scan -7 %d", "-7" },
        .{ "scan 1 {%d %d} a", "!different numbers of variable names and field specifiers" },
    });
}

test "a script that runs itself is an error and no crash" {
    const msg = "!too many nested evaluations (infinite loop?)";
    try check(&.{
        .{ "set s {eval $s}; eval $s", msg },
        .{ "set s {namespace eval :: $s}; eval $s", msg },
        .{ "set s {namespace eval n $s}; eval $s", msg },
        .{ "set s {try $s}; eval $s", msg },
        .{ "set s {catch $s; error [set errorInfo x]}; catch {eval $s}", "1" },
        .{ "set s {dict map {k v} {a 1} $s}; eval $s", msg },
        .{ "set s {subst {[eval $s]}}; eval $s", msg },
        .{ "set s {expr {[eval $s]}}; eval $s", msg },
        .{ "set s {uplevel 0 $s}; eval $s", msg },
        .{ "proc c {a b} {lsort -command c {1 2}}; c 1 2", msg },
        .{ "lsort -integer {3 1 2 1}", "1 1 2 3" },
        .{ "lsort -index 0 {{b 1} {a 2} {b 0} {a 1}}", "{a 2} {a 1} {b 1} {b 0}" },
        .{ "lsort -unique {b a b c a}", "a b c" },
    });
}

test "the bytecode: a changed core command takes the general path" {
    try check(&.{
        .{ "proc f {} {set x 1; rename set zset; catch {set x 2} m; rename zset set; list $x $m}; f", "1 {invalid command name \"set\"}" },
        .{ "proc f {} {set i 0; set r [incr i]; list $i $r}; f; proc incr {v args} {upvar $v x; set x 100; return hooked}; f", "100 hooked" },
        .{ "namespace eval n {proc set {args} {return mine}; proc f {} {set x 1}}; n::f", "mine" },
        .{ "proc f {} {set i 0; while {$i < 2} {incr i}; set i}; f; rename while w; proc while {args} {return mine}; f", "0" },
        .{ "proc f {} {set x 1}; f; rename set s2; rename s2 set; f", "1" },
    });
}

test "the bytecode: loops and return codes" {
    try check(&.{
        .{ "proc f {} {for {set i 0} {$i < 5} {incr i} {if {$i == 1} continue; if {$i == 3} break; lappend o $i}; list $o $i}; f", "{0 2} 3" },
        .{ "proc f {} {foreach x {1 2 3 4} {set y [if {$x == 2} {continue} else {list $x}]; if {$x == 4} break; lappend o $y}; set o}; f", "1 3" },
        .{ "proc f {} {set n 0; for {set i 0} {$i < 3} {incr i; break} {incr n}; list $n $i}; f", "1 1" },
        .{ "proc f {} {set n 0; while {[incr n] < 5} {if {$n == 2} {eval break}}; set n}; f", "2" },
        .{ "proc f {} {foreach {a b} {1 2 3} {lappend o $a:$b}; set o}; f", "1:2 3:" },
        .{ "proc f {} break; f", "!invoked \"break\" outside of a loop" },
        .{ "proc g {} {return -level 2 up}; proc f {} {g; return no}; f", "up" },
    });
}

test "the bytecode: slots and other frames" {
    try check(&.{
        .{ "proc f {} {set a 1; unset a; set l [info locals]; set b 2; list $l [lsort [info locals]] [info exists a]}; f", "{} {b l} 0" },
        .{ "proc u {} {upvar 1 v w; set w 7; incr w; uplevel 1 {set made 5}}; proc f {} {set v 1; u; list $v $made}; f", "8 5" },
        .{ "set g 10; proc f {} {global g; incr g; set h $g; list $g $h}; f", "11 11" },
        .{ "proc f {} {set x(1) 2; catch {set x 3} m; set m}; f", "can't set \"x\": variable is array" },
        .{ "proc f {} {set l {}; lappend l a; set m $l; lappend l b; lappend m c; list $l $m}; f", "{a b} {a c}" },
        .{ "set i 0; set t 0; while {$i < 4} {incr i; incr t $i}; set t", "10" },
        .{ "set a abc; append a d; set b $a; append a e; append b f; list $a $b", "abcde abcdf" },
        .{ "set d {a 1 b 2}; dict incr d a; set e $d; dict incr d b 5; list $d $e", "{a 2 b 7} {a 2 b 2}" },
    });
}

test "the bytecode: a dict in place stays a value" {
    try check(&.{
        .{ "proc f {} {set d {a 1 b 2}; dict incr d a; dict incr d a; set e $d; dict incr d a; dict set d b 9; list $d $e}; f", "{a 4 b 9} {a 3 b 2}" },
        .{ "proc r {n} {upvar 1 $n x; set c $x; dict incr x k; return $c}; proc f {} {set d {k 1}; dict incr d k; dict incr d k; set o [r d]; dict incr d k; list $d $o}; f", "{k 5} {k 3}" },
        .{ "proc f {} {set d {k 1}; dict incr d k; dict incr d k; foreach {a b} $d {dict incr d k; lappend o $a $b}; list $o $d}; f", "{k 3} {k 4}" },
        .{ "proc f {} {set d {k 1}; dict incr d k; dict incr d k; unset d; catch {set d} m; dict incr d q; list $m $d}; f", "{can't read \"d\": no such variable} {q 1}" },
        .{ "proc f {} {set d {k 1}; set r [dict incr d k]; dict incr d k; list $r $d}; f", "{k 2} {k 3}" },
    });
}

test "the bytecode: append" {
    try check(&.{
        .{ "proc f {} {set s a; append s b; set t $s; append s \"c$s\"; append t \"d[string length $s]\"; list $s $t}; f", "abcab abd5" },
        .{ "proc f {} {set s q; append s $s; append s \"$s$s\"; set s}; f", "qqqqqq" },
        .{ "proc f {} {set a(1) x; catch {append a y} m; set m}; f", "can't set \"a\": variable is array" },
        .{ "proc f {} {set i 7; append i \"x$i\"; set l [list a b]; append l c; list $i $l}; f", "7x7 {a bc}" },
    });
}

test "the bytecode: foreach and lmap with two or more lists" {
    try check(&.{
        .{ "proc f {} {set r {}; foreach x {1 2 3} y {a b} {lappend r $x$y}; set r}; f", "1a 2b 3" },
        .{ "proc f {} {set r {}; foreach {a b} {1 2 3 4 5} c {x y z w} {lappend r $a.$b.$c}; set r}; f", "1.2.x 3.4.y 5..z ..w" },
        .{ "proc f {} {set r {}; foreach a {1 2 3} a {x y} {lappend r $a}; list $r $a}; f", "{x y {}} {}" },
        .{ "proc f {} {set r {}; foreach x {} y {} {lappend r $x}; list $r [info exists x]}; f", "{} 0" },
        .{ "proc f {} {set l {1 2 3}; set m {a b c}; set r {}; foreach x $l y $m {lappend l 9; set m {}; lappend r $x$y}; list $r $l}; f", "{1a 2b 3c} {1 2 3 9 9 9}" },
        .{ "proc f {} {set r {}; foreach x {1 2 3 4} y {a b c d} {if {$x == 2} continue; if {$x == 4} break; lappend r $x$y}; list $r $x $y}; f", "{1a 3c} 4 d" },
        .{ "proc f {} {list [lmap x {1 2 3} y {a b} {list $x $y}] [lmap x {1 2 3 4} y {a b c d} {if {$x == 2} continue; if {$x == 4} break; set y}]}; f", "{{1 a} {2 b} {3 {}}} {a c}" },
        .{ "proc f {} {catch {foreach x {1 2} y \"\\{bad\" {}} m o; list $m [dict get $o -errorcode] [info exists x]}; f", "{unmatched open brace in list} {TCL VALUE LIST BRACE} 0" },
        .{ "proc f {} {catch {foreach x {1 2} {} {3} {}} m o; list $m [dict get $o -errorcode]}; f", "{foreach varlist is empty} {TCL OPERATION FOREACH NEEDVARS}" },
        .{ "proc f {} {array set arr {k 1}; catch {foreach x {1 2} arr {3 4} {}} m; list $m $x}; f", "{can't set \"arr\": variable is array} 1" },
        .{ "proc f {} {set ar(x) 0; upvar 0 ar(x) e; set r {}; foreach x {1 2} e {3 4} {lappend r $ar(x)}; set r}; f", "3 4" },
        .{ "proc f {} {foreach x {1 2} y {3 4} z {5 6 7} {lappend r $x$y$z}; set r}; f", "135 246 7" },
        .{ "proc f {} {set n 0; foreach x {1 2} y {3 4} {incr n}; list [foreach x {1} y {2} {}] $n}; f", "{} 2" },
        .{ "proc f {} {foreach x {1 2} y {3 4} {return $x$y}}; f", "13" },
        .{ "set r {}; set i 0; while {$i < 3} {incr i; set r [lmap x {1 2 3} y {a b} {list $x $y}]}; set r", "{1 a} {2 b} {3 {}}" },
        .{ "set i 0; while {$i < 3} {incr i; catch {foreach x {1 2} y {3 4} {error boom}} m o}; dict get $o -errorinfo", "boom\n    while executing\n\"error boom\"\n    (\"foreach\" body line 1)\n    invoked from within\n\"foreach x {1 2} y {3 4} {error boom}\"" },
        .{ "proc f {} {catch {lmap x {1 2} y {3 4} {error boom}} m o; dict get $o -errorinfo}; f; f", "boom\n    while executing\n\"error boom\"" },
        .{ "set i 0; while {$i < 3} {incr i; if {$i == 3} {unset -nocomplain a; array set a {}}; catch {lmap x {1 2} a {3 4} {}} m o}; dict get $o -errorinfo", "can't set \"a\": variable is array\n    (setting lmap loop variable \"a\")\n    invoked from within\n\"lmap x {1 2} a {3 4} {}\"" },
        // A trace that the body adds: the next passes write through it.
        .{ "set ::log {}; proc tr {n i op} {lappend ::log $n}; proc f {} {foreach x {1 2 3} y {4 5 6} {if {$x == 1} {trace add variable y write tr}}; set ::log}; f", "y y" },
    });
}

test "the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh" {
    try check(&.{
        .{ "proc p {} {catch {foreach x {1 2} {error boom}} m o; dict get $o -errorinfo}; p; p", "boom\n    while executing\n\"error boom\"" },
        .{ "proc p {} {catch {lmap x {1 2} {error boom}} m o; dict get $o -errorinfo}; p; p", "boom\n    while executing\n\"error boom\"" },
        .{ "proc p {} {catch {dict for {k v} {a 1} {error boom}} m o; dict get $o -errorinfo}; p; p", "boom\n    while executing\n\"error boom\"" },
        .{ "set i 0; while {$i < 3} {incr i; catch {dict for {k v} {a 1} {error boom}} m o}; dict get $o -errorinfo", "boom\n    while executing\n\"error boom\"\n    (\"dict for\" body line 1)\n    invoked from within\n\"dict for {k v} {a 1} {error boom}\"" },
        .{ "set i 0; while {$i < 3} {incr i; if {$i == 3} {unset -nocomplain a; array set a {}}; catch {foreach a {1 2} {}} m o}; dict get $o -errorinfo", "can't set \"a\": variable is array\n    (setting foreach loop variable \"a\")\n    invoked from within\n\"foreach a {1 2} {}\"" },
        .{ "set i 0; while {$i < 3} {incr i; if {$i == 3} {unset -nocomplain v; array set v {}}; catch {dict for {k v} {a 1} {}} m o}; dict get $o -errorinfo", "can't set \"v\": variable is array\n    while executing\n\"dict for {k v} {a 1} {}\"" },
    });
}

test "the bytecode: lindex with several indexes" {
    try check(&.{
        .{ "proc t {m i j} {list [lindex $m $i $j] [lindex $m $i $j 0] [lindex $m end end-1] [lindex $m 0x1 1] [lindex $m {1} 0]}; set m {{1 2 3} {4 {5 6} 7} {8 9}}; t $m 1 1; t $m 1 1", "{5 6} 5 8 {5 6} 4" },
        .{ "proc t {m} {list [catch {lindex $m 9 bad} e] $e [catch {lindex $m 0 bad} e] $e [catch {lindex $m {1 0} 0} e] $e}; t {{a b} c}; t {{a b} c}", "1 {bad index \"bad\": must be integer?[+-]integer? or end?[+-]integer?} 1 {bad index \"bad\": must be integer?[+-]integer? or end?[+-]integer?} 1 {bad index \"1 0\": must be integer?[+-]integer? or end?[+-]integer?}" },
        .{ "proc t {m} {lindex $m 0 0}; catch {t \"\\{\"} e; set e", "unmatched open brace in list" },
        .{ "proc t {} {set m {{1 2} {3 4}}; set a [lindex $m 1 0]; lset m 1 0 x; list $a $m}; t", "3 {{1 2} {x 4}}" },
        .{ "set m {{1 2} {3 4}}; set k 0; while {$k < 3} {incr k; set r [lindex $m 1 $k]}; set r", "" },
        .{ "proc t {} {set m {{1 2} {3 4}}; list [catch {lindex $m $nope $nope2} e] $e}; t", "1 {can't read \"nope\": no such variable}" },
        .{ "proc t {} {set a(1) 2; list [catch {lindex $a 0 0} e] $e}; t", "1 {can't read \"a\": variable is array}" },
        .{ "proc t {} {set m {{1 2} {3 4}}; set i 1; lset m 1 0 x; set r [lindex $m $i 0]; lset m 1 1 y; list $r $m [lindex $m 1 end]}; t; t", "x {{1 2} {x y}} y" },
        .{ "set gm {{a b} {c d}}; proc t {} {upvar #0 gm m; set i 1; lindex $m $i 1}; t", "d" },
    });
}

test "the bytecode: lset with several indexes" {
    try check(&.{
        .{ "proc t {} {set m {{1 2} {3 4}}; set c $m; lset m 1 0 x; lset m 0 1 y; list $m $c}; t; t", "{{1 y} {x 4}} {{1 2} {3 4}}" },
        .{ "proc t {} {set m {{1 2} {3 {4 5}}}; set r [lset m 1 1 0 z]; list $r $m}; t", "{{1 2} {3 {z 5}}} {{1 2} {3 {z 5}}}" },
        .{ "proc t {} {set m {{1 2} {3 4}}; list [catch {lset m 5 0 x} e] $e [catch {lset m 0 bad x} e] $e [catch {lset m 0 2 x} e] $e $m}; t", "1 {list index out of range} 1 {bad index \"bad\": must be integer?[+-]integer? or end?[+-]integer?} 0 {{1 2 x} {3 4}} {{1 2 x} {3 4}}" },
        .{ "proc t {} {set a(1) x; list [catch {lset a 0 0 x} e] $e}; t", "1 {can't read \"a\": variable is array}" },
        .{ "set gm {{a b} {c d}}; proc t {} {upvar #0 gm m; lset m 1 1 q; set m}; list [t] $gm", "{{a b} {c q}} {{a b} {c q}}" },
        .{ "proc t {} {set m {{1 2} {3 4}}; set row [lindex $m 1]; lset m 1 0 x; list $m $row}; t; t", "{{1 2} {x 4}} {3 4}" },
        .{ "proc t {} {set m [lrepeat 3 [lrepeat 3 0]]; for {set i 0} {$i < 3} {incr i} {for {set j 0} {$j < 3} {incr j} {lset m $j $i [expr {$i*3+$j}]}}; set m}; t", "{0 3 6} {1 4 7} {2 5 8}" },
        .{ "proc t {} {set m {{1 2} {3 4}}; lset m 1 end y; lset m end 0 z; lset m {0 0} w; set m}; t", "{w 2} {z y}" },
    });
}

test "the list instructions read a tensor by its string form" {
    try check(&.{
        .{ "package require ztcl::tensor; set t [ztcl::tensor of {1 2 3}]; proc p {t} {set r {}; foreach x $t y {a b c d e} {lappend r $x$y}; set m [list $t {p q}]; lappend r [lindex $t 3 0] [lindex $m 0 3 0] [lmap x $t y {1} {set x}]; set u $t; lset u 3 0 9; lappend r $u}; p $t; p $t", "tensora f32b 3c {1.0 2.0 3.0d} e 1.0 1.0 {tensor f32 3 {1.0 2.0 3.0}} {tensor f32 3 {9 2.0 3.0}}" },
    });
}

test "a literal word with the text of a double keeps its string" {
    try check(&.{
        .{ "proc t {} {set l [lrepeat 2 0.0]; list $l [string length [lindex $l 0]] [string is double [lindex $l 0]] [catch {lindex {a b} 0.0} e] $e}; t; t", "{0.0 0.0} 3 1 1 {bad index \"0.0\": must be integer?[+-]integer? or end?[+-]integer?}" },
        .{ "proc t {} {list 1.50 1e3 0.1 -0.0 2.5 [string length 2.5] [dict get [dict create 1.5 a] 1.5] [catch {incr x 1.0} e] $e}; t; t", "1.50 1e3 0.1 -0.0 2.5 3 a 1 {expected integer but got \"1.0\"}" },
    });
}

test "lindex checks each index after an index out of the list, as tclsh does" {
    try check(&.{
        .{ "lindex {a b} 5 bad", "!bad index \"bad\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "lindex {a b} {5 bad}", "!bad index \"bad\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "lindex {a b} -1 end+x", "!bad index \"end+x\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "lindex {a b} 5 end-1 7", "" },
        .{ "lindex {a {b c}} 1 9 1", "" },
    });
}

test "the bytecode: foreach with two lists counts one compute unit for each pass, as with one list" {
    const used = struct {
        fn f(script: []const u8) !u64 {
            var it: tcl.Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            _ = try it.eval(script);
            it.compute_limit = 1000;
            _ = try it.eval("p");
            return 1000 - it.compute_limit;
        }
    }.f;
    const one = try used("proc p {} {foreach x {1 2 3} {set q $x}}");
    try std.testing.expectEqual(one, try used("proc p {} {foreach x {1 2 3} y {4} {set q $x}}"));
    try std.testing.expectEqual(one, try used("proc p {} {foreach {x z} {1 2 3 4 5} y {4 5 6} {set q $x}}"));
    // The general command, with a body that is no literal. `list` uses
    // one more compute unit.
    try std.testing.expectEqual(one + 1, try used("proc p {} {foreach x {1 2 3} y {4} [list set q 1]}"));
    // The compute limit stops the loop.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc p {} {set l [lrepeat 1000 1]; foreach x $l y $l {}}");
    it.compute_limit = 100;
    try std.testing.expectError(error.TclError, it.eval("p"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
}

test "a large dict keeps the order and the value semantics" {
    try check(&.{
        // New keys, then reads in the order of the first insert.
        .{ "set d {}; for {set i 0} {$i < 1000} {incr i} {dict set d k$i $i}; list [dict size $d] [dict get $d k777] [lindex [dict keys $d] 999] [dict exists $d k1000]", "1000 777 k999 0" },
        // A copy keeps its keys when the first dict gets more keys.
        .{ "set d {}; for {set i 0} {$i < 100} {incr i} {dict set d $i x}; set c $d; for {} {$i < 200} {incr i} {dict set d $i y}; list [dict size $c] [dict exists $c 150] [dict size $d] [dict exists $d 150]", "100 0 200 1" },
        // Two copies grow apart from one buffer.
        .{ "set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; set a $d; set b $d; dict set a new 1; dict set b new 2; dict set b other 3; list [dict get $a new] [dict get $b new] [dict size $a] [dict size $b] [dict exists $a other]", "1 2 41 42 0" },
        // An integer key and its string form are one key.
        .{ "set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; dict set d [string trim { 7 }] y; list [dict size $d] [dict get $d 7] [dict get $d [expr {3 + 4}]]", "40 y y" },
        // A key with another text of the same number is a new key.
        .{ "set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; dict set d 07 y; list [dict size $d] [dict get $d 7] [dict get $d 07]", "41 x y" },
        // In a proc: new keys and updates, with a copy in the middle.
        .{ "proc p {} {set d {}; for {set i 0} {$i < 100} {incr i} {dict set d $i 0; dict incr d $i 5}; set c $d; dict incr d 3 10; dict set d new 1; list [dict get $c 3] [dict get $d 3] [dict size $c] [dict size $d]}; p", "5 15 100 101" },
        // Remove and insert after a large dict.
        .{ "set d {}; for {set i 0} {$i < 50} {incr i} {dict set d $i $i}; dict unset d 25; dict set d 25 back; list [dict size $d] [lindex [dict keys $d] end] [dict exists $d 24]", "50 25 1" },
        // A list with repeated keys becomes a dict with the last value.
        .{ "set l {}; for {set i 0} {$i < 100} {incr i} {lappend l [expr {$i % 20}] $i}; list [dict size $l] [dict get $l 3] [lindex [dict keys $l] 19]", "20 83 19" },
        // A list append after a dict view does not change the dict.
        .{ "set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; set l $d; lappend l extra; dict set d new 1; list [llength $l] [lindex $l end] [dict size $d] [dict get $d new]", "81 extra 41 1" },
    });
}

fn evalStr(it: *tcl.Interp, script: []const u8) ![]const u8 {
    return it.str(try it.eval(script));
}

test "the list parse cache keeps each read correct" {
    try check(&.{
        // Reads of one string, then an append that extends the string.
        .{ "set s [string repeat {a b } 20]; llength $s; llength $s; append s {c d}; list [llength $s] [lindex $s end]", "42 d" },
        // A write to a parsed copy leaves the string as it was.
        .{ "set s [string repeat {a b } 20]; llength $s; llength $s; set t $s; lset t 0 z; list [lindex $s 0] [lindex $t 0]", "a z" },
        .{ "set s [string repeat {a b } 20]; llength $s; llength $s; lappend s q; list [llength $s] [lindex $s end]", "41 q" },
        // A bad list gives the error at each read.
        .{ "set s \"[string repeat {a } 20]\\{\"; catch {llength $s}; catch {llength $s}; llength $s", "!unmatched open brace in list" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    _ = try it.eval("set s [string repeat {x y } 30]; llength $s; llength $s");
    try it.compact(&.{}, .{});
    _ = try it.eval("set junk [string repeat {p q r } 30]");
    try std.testing.expectEqualStrings("60", try evalStr(&it, "llength $s"));
    try std.testing.expectEqualStrings("y", try evalStr(&it, "lindex $s 59"));
}

test "compact keeps the commands and returns the memory" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    _ = try it.eval(
        \\proc add {a {b 2}} { expr {$a + $b} }
        \\namespace eval m { variable n 5; proc f {} { variable n; incr n }; namespace export f; namespace ensemble create }
        \\namespace eval u { namespace import ::m::f }
        \\array set arr {x 1 y {2 3}}
        \\set big {}; for {set i 0} {$i < 100} {incr i} {dict set big k$i $i}
        \\upvar #0 arr alias
    );
    const before = it.memUsed();
    _ = try it.eval("for {set i 0} {$i < 2000} {incr i} {set junk [string repeat x 4000]}");
    try std.testing.expect(it.memUsed() > before + (4 << 20));
    try it.compact(&.{}, .{});
    try std.testing.expect(it.memUsed() < before + (1 << 16));
    try std.testing.expectEqualStrings("5", try evalStr(&it, "add 3"));
    try std.testing.expectEqualStrings("6", try evalStr(&it, "m f"));
    try std.testing.expectEqualStrings("7", try evalStr(&it, "u::f"));
    try std.testing.expectEqualStrings("2 3", try evalStr(&it, "set alias(y)"));
    try std.testing.expectEqualStrings("77", try evalStr(&it, "dict get $big k77"));
    try std.testing.expectEqualStrings("4000", try evalStr(&it, "string length $junk"));
    // A second pass after the proc compiled again.
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("9", try evalStr(&it, "add 4 5"));
    // The memory stays flat over many evaluations.
    var peak: usize = 0;
    for (0..50) |n| {
        _ = try it.eval("set junk [string repeat y 100000]; add 1 1");
        try it.compact(&.{}, .{});
        if (n == 5) peak = it.memUsed();
        if (n > 5) try std.testing.expect(it.memUsed() <= peak + 4096);
    }
}

test "compact keeps a root value and leaves shared data shared" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    var roots = [_]tcl.Value{
        try it.eval("list a {b c} [list d [expr {1 + 2}]]"),
        try it.eval("set s [string repeat abc 10]; string range $s 3 8"),
    };
    try it.compact(&roots, .{});
    try std.testing.expectEqualStrings("a {b c} {d 3}", try it.str(roots[0]));
    try std.testing.expectEqualStrings("abcabc", try it.str(roots[1]));
    // Each level holds the last level twice. A copy with no sharing
    // needs 2^40 cells.
    _ = try it.eval("set d x; for {set i 0} {$i < 40} {incr i} {set d [list $d $d]}");
    const used = it.memUsed();
    try it.compact(&.{}, .{});
    try std.testing.expect(it.memUsed() <= used);
    // Many overlapping substrings of one string copy their bytes once.
    _ = try it.eval("set t [string repeat q 20000]; set l {}; for {set i 0} {$i < 20000} {incr i} {lappend l [string range $t 0 $i]}");
    const used2 = it.memUsed();
    try it.compact(&.{}, .{});
    try std.testing.expect(it.memUsed() <= used2);
    try std.testing.expectEqualStrings("1234", try evalStr(&it, "string length [lindex $l 1233]"));
    // A deep list uses the work list and no native stack.
    _ = try it.eval("set deep x; for {set i 0} {$i < 200000} {incr i} {set deep [list $deep]}");
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("1", try evalStr(&it, "llength $deep"));
}

test "the text cache gives the same script to a text that comes again" {
    try check(&.{
        // A redefined command and a changed namespace give a new lookup.
        .{ "proc p {} {return g}; namespace eval n1 {proc p {} {return n1}}; set r {}; foreach k {1 2} {lappend r [eval p {}] [namespace eval n1 {eval p {}}]}; proc p {} {return h}; lappend r [eval p {}]", "g n1 g n1 h" },
        // A renamed command gives a new lookup.
        .{ "proc p {} {return a}; set r [eval p {}]; rename p q; proc p {} {return b}; lappend r [eval p {}] [eval q {}]", "a b a" },
        // A syntax error gives the error at each eval.
        .{ "set r {}; foreach k {1 2} {lappend r [catch {eval {set x [} {}} m] $m}; set r", "1 {missing close-bracket} 1 {missing close-bracket}" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A text that comes again at a new address has one script.
    _ = try it.eval("proc t {} {eval {set y 0} {;for {set i 0} {$i < 3} {incr i} {incr y}}; return $y}; t; t");
    var n: usize = 0;
    for (it.text_cache) |e| if (e.script != null) {
        n += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), n);
    // The count and the bytes stay in their bounds.
    _ = try it.eval("for {set i 0} {$i < 200} {incr i} {eval set z$i [string repeat x 4000]}");
    try std.testing.expect(it.text_cache_used <= 256 << 10);
    try it.compact(&.{}, .{});
    try std.testing.expectEqual(@as(usize, 0), it.text_cache_used);
    try std.testing.expectEqualStrings("3", try evalStr(&it, "t"));
    try it.reset();
    try std.testing.expectEqual(@as(usize, 0), it.text_cache_used);
}

fn callCompact(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    it.compact(&.{}, .{}) catch |e| switch (e) {
        error.InterpBusy => return .{ .str = "busy" },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = "done" };
}

test "compact refuses to run inside a script, and clears variables on request" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("callcompact", callCompact);
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "callcompact"));
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "proc p {} {callcompact}; p"));
    _ = it.eval("error boom") catch {};
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings("boom", try evalStr(&it, "set errorInfo; lindex $errorInfo 0"));
    _ = try it.eval("set v 1; namespace eval n {variable w 2}; proc q {} {return ok}");
    try it.compact(&.{}, .{ .vars = .clear });
    try std.testing.expectEqualStrings("0 0 ok 8.6", try evalStr(&it, "list [info exists v] [info exists n::w] [q] $tcl_version"));
}

test "compact keeps the point programs" {
    var state: tcl.point.State = .{};
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.point.install(&it, &state);
    _ = try it.eval("point proc f {x} { offset [expr {$x * 2}] }");
    _ = try it.eval("string repeat z 100000");
    try it.compact(&.{}, .{});
    const p = state.program("f") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("f", p.name);
    try std.testing.expect(p.ops.len > 0);
    try std.testing.expectEqualStrings("f", (try evalStr(&it, "info procs f")));
}

test "big integers follow the overflow of Tcl" {
    try check(&.{
        .{ "expr {2**64}", "18446744073709551616" },
        .{ "expr {1<<64}", "18446744073709551616" },
        .{ "expr {-9223372036854775808 - 1}", "-9223372036854775809" },
        .{ "expr {9223372036854775807 * 2}", "18446744073709551614" },
        .{ "expr {0xFFFFFFFFFFFFFFFF}", "18446744073709551615" },
        .{ "expr {~0xFFFFFFFFFFFFFFFF}", "-18446744073709551616" },
        .{ "expr {18446744073709551616 % 7}", "2" },
        .{ "expr {(2**70) / (2**68)}", "4" },
        .{ "expr {abs(-9223372036854775808)}", "9223372036854775808" },
        .{ "expr {entier(1e30)}", "1000000000000000019884624838656" },
        .{ "expr {wide(2**64 + 5)}", "5" },
        .{ "expr {-340282366920938463463374607431768211457 | 0xFFFFFFFFFFFFFFFF}", "-340282366920938463463374607431768211457" },
        .{ "set i 9223372036854775807; incr i", "9223372036854775808" },
        .{ "proc p {} {set i 9223372036854775807; incr i; incr i -1; return $i}; p", "9223372036854775807" },
        .{ "set d {}; dict incr d k 9223372036854775807; dict incr d k; dict get $d k", "9223372036854775808" },
        .{ "format %lld 18446744073709551616", "18446744073709551616" },
        .{ "catch {expr {1 << 18446744073709551615}} r; set r", "integer value too large to represent" },
    });
}

test "the inline list and string reads keep the command semantics" {
    try check(&.{
        .{ "proc p {} {set l {a {b c} d}; list [llength $l] [lindex $l 1] [lindex $l end] [lindex $l 9] [lindex $l -1] [lindex $l {1 0}]}; p", "3 {b c} d {} {} b" },
        .{ "proc p {} {set s abc; list [string length $s] [string index $s 1] [string index $s end] [string index $s 9]}; p", "3 b c {}" },
        .{ "proc p {} {set s \"a \\{b\"; llength $s}; p", "!unmatched open brace in list" },
        .{ "proc p {} {lindex {a b} x}; p", "!bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?" },
        .{ "proc p {} {llength {a b}}; p; rename llength ll; proc llength {x} {return custom}; p", "custom" },
        .{ "proc p {} {lindex {a b} 1}; p; rename lindex li; proc lindex {l i} {return mine}; p", "mine" },
        .{ "proc p {} {string length abc}; p; rename string st; proc string {args} {return other}; p", "other" },
        .{ "namespace eval n {proc llength {x} {return inner}; proc q {} {llength {a b}}}; n::q", "inner" },
    });
}

test "recursion through subst, an ensemble, and unknown stays bounded" {
    try check(&.{
        .{ "set s {[subst $s]}; catch {subst $s} m; set m", "too many nested evaluations (infinite loop?)" },
        .{ "namespace ensemble create -command e1 -map {a {e1 a}}; catch {e1 a} m; set m", "too many nested evaluations (infinite loop?)" },
        .{ "proc unknown args {nosuch2 x}; catch {nosuch1} m; set m", "invalid command name \"nosuch2\"" },
    });
}

test "traces, upvar to an element, and tcl_precision" {
    try check(&.{
        .{ "proc w {n i o} {set ::log [list $n $i $o]}; trace add variable x write w; set x 1; set log", "x {} write" },
        .{ "proc u {} {upvar 1 q(1) y; set y 5}; u; set q(1)", "5" },
        .{ "set tcl_precision 3; set r [string cat [expr {1/3.0}]]; set tcl_precision 0; set r", "0.333" },
        .{ "::tcl::mathop::+ 1 2 3", "6" },
        .{ "tcl::prefix match {apple banana} b", "banana" },
    });
}

test "coroutines and tail calls" {
    if (!@import("coro.zig").supported) return error.SkipZigTest;
    try check(&.{
        .{ "coroutine c1 apply {{} {set v [yield 1]; return $v}}; tcl::unsupported::inject c1 string cat A; c1 R", "A" },
        .{ "proc g {} {set i 0; while 1 {yield [incr i]}}; list [coroutine c g] [c] [c]", "1 2 3" },
        .{ "proc g {} {yield 1; return 2}; coroutine c g; list [c] [info commands c]", "2 {}" },
        .{ "proc g {} {set x [yield a]; return $x}; coroutine c g; c hello", "hello" },
        .{ "catch {yield 1} m; set m", "yield can only be called in a coroutine" },
        .{ "proc g {} {catch {yield 1}; set ::after 1}; coroutine c g; rename c {}; info exists ::after", "0" },
        .{ "proc r {n} {r [incr n]}; catch {coroutine c r 0} m; set m", "too many nested evaluations (infinite loop?)" },
        .{ "proc f {n a} {if {$n == 0} {return $a}; tailcall f [expr {$n-1}] [expr {$a+1}]}; f 5000 0", "5000" },
        // A yield in the compare command of lsort fails, and lsort calls
        // the command with the left element first.
        .{ "proc f {a b} {catch yield; return 1}; coroutine c lsort -command f {a b}", "b a" },
        .{ "proc f {a b} {catch yield m; return $m}; catch {coroutine c lsort -command f {a b}} m; set m", "-compare command returned non-integer result" },
        // The end of the command goes out with its code.
        .{ "set r {}; foreach k {0 1 2 3 4 5} {lappend r [catch {coroutine c return -level 0 -code $k}]}; set r", "0 1 2 3 4 5" },
        // The command resolves in the namespace of `coroutine`.
        .{ "proc a {} {return global}; namespace eval b {proc a {} {return local}}; namespace eval b {coroutine c a}", "local" },
        .{ "proc a {} {info coroutine}; proc b {} {rename [info coroutine] {}; a}; coroutine c b", "" },
        // yieldto in a namespace deleted while the coroutine waits.
        .{ "namespace eval q {}; proc q::b {} {yield 1; yieldto ::return -level 0 2}; coroutine c q::b; namespace delete q; namespace eval q {}; catch c m; set m", "yieldto called in deleted namespace" },
        .{ "proc b {} {yield 1; yieldto ::return -level 0 2}; coroutine c b; c", "2" },
        // inject and corotype of tcl::unsupported.
        .{ "coroutine c apply {{} {foreach i {1 2} yield}}; set ::r none; tcl::unsupported::inject c set ::r done; c; set ::r", "done" },
        .{ "coroutine c eval {yield; yield 1; yieldto string cat 2; ::tcl::unsupported::corotype [info coroutine]}; list [c] [tcl::unsupported::corotype c] [c] [tcl::unsupported::corotype c] [c]", "1 yield 2 yieldto active" },
        .{ "catch {tcl::unsupported::corotype set} m; set m", "can only get coroutine type of a coroutine" },
    });
}

test "the optional commands are absent by default" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A build with modules has the small `package` by default.
    try std.testing.expect((it.findCommand("package") == null) == (modules.table.len == 0));
    for ([_][]const u8{ "tui::frame", "ztcl::sysinfo", "ztcl::sysinfo::sample", "ztcl::sysinfo::signal", "ztcl::sysinfo::nice", "interp", "clock", "file", "open", "socket", "exec", "pid", "auto_execok", "time", "timerate", "chan", "encoding", "source", "load", "cd", "pwd", "glob", "after", "vwait", "update", "fileevent", "fblocked", "tcl::Bgerror", "ztcl::open", "ztcl::notify", "ztcl::device", "ztcl::location", "ztcl::motion", "ztcl::audio", "ztcl::mac::keychain", "ztcl::mac::defaults", "ztcl::win::registry", "ztcl::win::credential", "ztcl::win::folder" }) |name| {
        try std.testing.expect(it.findCommand(name) == null);
    }
    try std.testing.expectEqualStrings("1 {invalid command name \"pid\"}", try it.str(try it.eval("list [catch {pid} m] $m")));
}

test "ztcl::vt keeps a terminal state with no capability" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqual(@as(u32, 0), it.capabilities);
    try std.testing.expectEqualStrings("vt0 {[2;7R} {hello {red 中}} {6 1} 2", try it.str(try it.eval(
        \\package require ztcl::vt
        \\set t [ztcl::vt new -size {10 3}]
        \\ztcl::vt dirty $t
        \\set r [ztcl::vt feed $t "hello\r\n\x1b\[1;31mred\x1b\[0m \u4e2d\x1b\[6n"]
        \\list $t [string range $r 1 end] [ztcl::vt rows $t 0 1] [ztcl::vt cursor $t] [llength [ztcl::vt dirty $t]]
    )));
    try std.testing.expectEqualStrings("{r 1 1 {} bold} {中 2 {} {} {}} {{} 0 {} {} {}}", try it.str(try it.eval(
        \\set row [lindex [ztcl::vt cells $t 1] 0]
        \\list [lindex $row 0] {*}[lrange $row 4 5]
    )));
    try std.testing.expectEqualStrings("1 {4 2} 1", try it.str(try it.eval(
        \\ztcl::vt feed $t "a\r\nb\r\nc\r\n"
        \\ztcl::vt resize $t 4 2
        \\list [expr {[ztcl::vt scrollback $t] > 0}] [ztcl::vt size $t] [dict get [ztcl::vt modes $t] cursor_visible]
    )));
    // The interpreter frees a terminal that the script did not delete.
    _ = try it.eval("ztcl::vt new");
    try std.testing.expectEqualStrings("can not find terminal \"vt0\"", try it.str(try it.eval("ztcl::vt delete vt0; catch {ztcl::vt size vt0} m; set m")));
}

test "ztcl::vt checks the subcommand and the count before the handle (#713)" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::vt");
    const cases = [_][2][]const u8{
        .{ "ztcl::vt g vt0", "{unknown subcommand \"g\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete} {TCL LOOKUP SUBCOMMAND g}" },
        .{ "ztcl::vt bogus", "{unknown subcommand \"bogus\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete} {TCL LOOKUP SUBCOMMAND bogus}" },
        .{ "ztcl::vt size vt99 x", "{wrong # args: should be \"ztcl::vt size handle\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt size", "{wrong # args: should be \"ztcl::vt size handle\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt resize vt99 10", "{wrong # args: should be \"ztcl::vt resize handle cols rows\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt rows vt99 0 1 2", "{wrong # args: should be \"ztcl::vt rows|cells handle ?first? ?last?\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt rows vt99 0 1", "{can not find terminal \"vt99\"} {ZTCL VT HANDLE}" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; list $m [dict get $o -errorcode]", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "a built-in module installs once and runs with the limits" {
    if (modules.find("ztcl::hello") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1.0 0.9 1 {hello, a}", try it.str(try it.eval(
        \\list [package require ztcl::hello] [package require hello] $::ztcl::hello::installs [hello a]
    )));
    // The full command sees the modules too.
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1.0 1", try it.str(try it.eval("list [package require ztcl::hello] $::ztcl::hello::installs")));
    // `package forget` hides a built-in name, as it does a script package.
    try std.testing.expectEqualStrings("0 1 1", try it.str(try it.eval("package forget ztcl::hello; list [expr {\"ztcl::hello\" in [package names]}] [expr {\"hello\" in [package names]}] [catch {package require ztcl::hello}]")));

    // The script of a module stops at the compute limit.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    it2.compute_limit = 3;
    try std.testing.expectError(error.TclError, it2.eval("package require ztcl::hello"));
    try std.testing.expect(it2.findCommand("ztcl::hello") == null);
}

test "a module that needs a capability gives an error" {
    if (modules.find("ztcl::hellonet") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {module \"ztcl::hellonet\" needs the capability socket} {ZT PACKAGE CAPABILITY socket}", try it.str(try it.eval(
        \\list [catch {package require ztcl::hellonet} m o] $m [dict get $o -errorcode]
    )));
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("{} 1.0", try it.str(try it.eval(
        \\package require ztcl::hello; interp create c; list [c eval {info commands ztcl::hello}] [c eval {package require ztcl::hello}]
    )));
}

test "ztcl::tls needs socket and channels" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {ZT PACKAGE CAPABILITY channels}", try it.str(try it.eval(
        \\list [catch {package require ztcl::tls} m o] [dict get $o -errorcode]
    )));
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("0.1", try it.str(try it.eval("package require ztcl::tls")));
    // The default network policy allows loopback only.
    try std.testing.expectEqualStrings("1 {ZTCL NET DENIED}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket 192.0.2.1 443} m o] [dict get $o -errorcode]
    )));
    try std.testing.expectEqualStrings("1 {bad option \"-x\": must be -alpn, -cadata, -servername, or -verify}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket -x 1 127.0.0.1 443} m] $m
    )));
    try std.testing.expectEqualStrings("1 {-cadata has no certificate}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket -cadata junk 127.0.0.1 443} m] $m
    )));
}

/// A TCP server on loopback that reads the ClientHello, answers with
/// bytes that are not TLS, and closes.
const NotTls = struct {
    server: std.Io.net.Server,

    fn run(n: *NotTls) void {
        const io = std.testing.io;
        const s = n.server.accept(io) catch return;
        defer s.close(io);
        var buf: [512]u8 = undefined;
        var r = s.reader(io, &buf);
        _ = r.interface.peek(5) catch return;
        var wb: [64]u8 = undefined;
        var w = s.writer(io, &wb);
        w.interface.writeAll("HTTP/1.0 400 Bad Request\r\n\r\n") catch return;
        w.interface.flush() catch return;
    }
};

test "ztcl::tls socket closes the channel after a failed handshake" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var n: NotTls = .{ .server = try addr.listen(io, .{}) };
    defer n.server.deinit(io);
    const th = try std.Thread.spawn(.{}, NotTls.run, .{&n});
    defer th.join();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    const script = try std.fmt.allocPrint(std.testing.allocator,
        \\package require ztcl::tls
        \\list [catch {{ztcl::tls socket -verify 0 127.0.0.1 {d}}} m o] [dict get $o -errorcode] $m [llength [lsearch -all [chan names] sock*]]
    , .{n.server.socket.address.getPort()});
    defer std.testing.allocator.free(script);
    // The first byte of the HTTP reply is no content type of TLS (#735).
    try std.testing.expectEqualStrings("1 {ZTCL TLS ERROR unexpected_message} {TLS error: UnexpectedMessage (alert unexpected_message)} 0", try it.str(try it.eval(script)));
}

test "the http package of the Tcl library" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The library packages need the full `package` command.
    try std.testing.expectEqual(error.TclError, it.eval("package require http"));
    try it.allow(@backingInt(tcl.interp.Capability.package) | @backingInt(tcl.interp.Capability.socket) |
        @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try std.testing.expectEqualStrings("2.9.8 {1.0 2.9.8}", try it.str(try it.eval(
        \\list [package require http] [lsort [package versions http]]
    )));
    try std.testing.expectEqualStrings("a=1&b=x%20y%26z 1 {Unsupported URL: http:junk} 1 {Invalid port number: 99999}", try it.str(try it.eval(
        \\list [http::formatQuery a 1 b "x y&z"] [catch {http::geturl http:junk} m] $m [catch {http::geturl http://h:99999/} m] $m
    )));
    // A request to a server of the same interpreter, on loopback.
    try std.testing.expectEqualStrings("200 {GET /a?b=1} 5 text/plain", try it.str(try it.eval(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list serve $s]
        \\}
        \\proc serve {s} {
        \\    if {[gets $s line] <= 0} return
        \\    set ::got [lrange $line 0 1]
        \\    while {[gets $s l] > 0} {}
        \\    puts $s "HTTP/1.1 200 OK\nContent-Type: text/plain\nContent-Length: 5\nConnection: close\n"
        \\    fconfigure $s -translation binary
        \\    puts -nonewline $s hello
        \\    close $s
        \\}
        \\set srv [socket -server accept -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set t [http::geturl http://127.0.0.1:$port/a?b=1]
        \\close $srv
        \\list [http::ncode $t] $::got [http::size $t] [dict get [http::meta $t] Content-Type]
    )));
    // Version 1.0 has the global commands.
    var it1: tcl.Interp = undefined;
    try it1.init(std.testing.allocator);
    defer it1.deinit();
    try it1.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1.0 a+b=%7e", try it1.str(try it1.eval(
        \\list [package require http 1.0] [http_formatQuery "a b" ~]
    )));
}

test "the opt package of the Tcl library" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("0.4.9 {a 0 3} {b 1 4} 1", try it.str(try it.eval(
        \\package require opt
        \\::tcl::OptProc p {{x -string "a word"} {-flag} {?n? 3 "a count"}} {list $x $flag $n}
        \\list [package present opt] [p a] [p b -FL 4] [catch {p -x}]
    )));
}

test "the safe package of the Tcl library" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package) | @backingInt(tcl.interp.Capability.interp));
    // The first call loads the package through auto_index.
    try std.testing.expectEqualStrings("{$p(:0:)} {$p(:1:)} 42 1 1 {not allowed to invoke subcommand exists of file} 0", try it.str(try it.eval(
        \\set c [safe::interpCreate -accessPath {/a /b}]
        \\set r [interp eval $c {set auto_path}]
        \\lappend r [interp eval $c {expr {6 * 7}}] [catch {interp eval $c {source /etc/passwd}}]
        \\lappend r [catch {interp eval $c {file exists /}} m] $m
        \\safe::interpDelete $c
        \\lappend r [interp exists $c]
        \\lrange $r 0 end
    )));
}

test "package provides Tcl at the patch level" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval(
        \\list [expr {[package require Tcl 8.6] eq $tcl_patchLevel}] [catch {package require Tcl 9}] [expr {"Tcl" in [package names]}]
    )));
}

test "interp limit commands: the stop, the callback, and no escape" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const cases = [_][2][]const u8{
        .{ "interp limit", "!wrong # args: should be \"interp limit path limitType ?-option value ...?\"" },
        .{ "interp limit {} foo", "!bad limit type \"foo\": must be commands or time" },
        .{ "interp limit {} commands -value 10", "!limits on current interpreter inaccessible" },
        .{ "interp create c; interp limit c commands", "-command {} -granularity 1 -value {}" },
        .{ "interp limit c time", "-command {} -granularity 10 -milliseconds {} -seconds {}" },
        .{ "c limit commands -foo", "!bad option \"-foo\": must be -command, -granularity, or -value" },
        .{ "c limit commands -value -1", "!command limit value must be at least 0" },
        .{ "c limit commands -granularity 0", "!granularity must be at least 1" },
        // No clock: a time limit cannot be set.
        .{ "c limit time -seconds 1", "!the embedder gave no clock" },
        // The stop is at the value, in the interpreter and in the JIT.
        .{ "c limit commands -value 1000; list [catch {c eval {while 1 {}}} m o] $m [dict get $o -errorcode]", "1 {command count limit exceeded} {TCL LIMIT COMMANDS}" },
        .{ "c limit commands -value {}; c eval {info cmdcount}", "1001" },
        // `catch` in the child does not stop it, and later commands fail.
        .{ "c limit commands -value 2000; list [catch {c eval {catch {while 1 {}}; set x no}} m] $m [catch {c eval {set y 1}}]", "1 {command count limit exceeded} 1" },
        // A grandchild counts in the child.
        .{ "c limit commands -value {}; interp create {c g}; c limit commands -value 5000; catch {c eval {g eval {while 1 {}}}} m; set m", "command count limit exceeded" },
        // The callback runs in the parent and raises the limit.
        .{ "c limit commands -value {}; set n 0; c limit commands -value 6000 -command {incr n; c limit commands -value [expr {[c limit commands -value] + 300}]}; c eval {set k 0; while {$k < 1000} {incr k}}; list $n [c eval {set k}]", "4 1000" },
        // Units of an alias into the parent do not count in the child.
        .{ "c limit commands -value {} -command {}; proc spin {} {for {set i 0} {$i < 5000} {incr i} {}}; interp alias c spin {} spin; set a [c eval {info cmdcount}]; c eval spin; expr {[c eval {info cmdcount}] - $a < 10}", "1" },
        .{ "interp delete c; interp create d; d limit commands -value 10 -command {interp delete d}; catch {d eval {while 1 {}}} m; list $m [interp exists d]", "{command count limit exceeded} 0" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

var limit_clock_us: i64 = 0;
fn limitClock(_: ?*anyopaque) i64 {
    limit_clock_us += 10_000;
    return limit_clock_us;
}

test "interp limit time with the clock of the embedder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    limit_clock_us = 0;
    it.clock_host = .{ .now = limitClock };
    const cases = [_][2][]const u8{
        .{ "interp create c; c limit time -seconds 1 -milliseconds 1500; list [c limit time -seconds] [c limit time -milliseconds]", "2 500" },
        .{ "list [catch {c eval {while 1 {}}} m o] $m [dict get $o -errorcode]", "1 {time limit exceeded} {TCL LIMIT TIME}" },
        .{ "c limit time -seconds {}; c eval {set a 1}", "1" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

/// Runs `script` in `it` and compares the result, or "!" and the message.
fn expectCase(it: *tcl.Interp, script: []const u8, want: []const u8) !void {
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("script: {s}\nwant: {s}\ngot:  {s}\n", .{ script, want, got });
        return error.TestUnexpectedResult;
    }
}

test "interp cancel and the uncatchable unwind" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("1 {eval canceled} {TCL CANCEL ICANCEL {eval canceled}}", try it.str(try it.eval("list [catch {interp cancel; while 1 {}} m o] $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("0 {eval canceled}", try it.str(try it.eval("interp create c; list [catch {c eval {catch {interp cancel; while 1 {}} m; set m}} r] $r")));
    try std.testing.expectEqualStrings("1 {eval unwound} ok", try it.str(try it.eval("list [catch {c eval {interp cancel -unwind; catch {while 1 {}}; set y not}} r] $r [c eval {set z ok}]")));
    try std.testing.expectEqualStrings("1 {could not find interpreter \"nosuch\"}", try it.str(try it.eval("list [catch {interp cancel nosuch} r] $r")));
    // An embedder call from another thread, as `cancelEval` allows. A
    // cancel that comes before the script starts stops it at its first
    // check point, so the test does not catch the error in the script.
    const S = struct {
        fn run(x: *tcl.Interp) void {
            x.cancelEval(false, "from a thread") catch {};
        }
    };
    const th = try std.Thread.spawn(.{}, S.run, .{&it});
    const r = it.eval("while 1 {}");
    th.join();
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("from a thread", try it.str(it.result));
    // A message longer than `cancel_max` stops at the end of the buffer.
    const long: [tcl.Interp.cancel_max + 10]u8 = @splat('x');
    try it.cancelEval(false, &long);
    try std.testing.expectError(error.TclError, it.eval("while 1 {}"));
    try std.testing.expectEqual(@as(usize, tcl.Interp.cancel_max), (try it.str(it.result)).len);
}

test "a child has no more capabilities than its parent" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The child has no full `package`: `ifneeded` needs the capability.
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval("interp create c; list [c eval {catch {package ifneeded a 1 {}}}] [interp issafe c]")));
    try std.testing.expectEqualStrings("interp", try it.str(try it.eval("c eval {info commands interp}")));
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("interp create -safe s; list [s eval {info commands interp}]")));
    try std.testing.expectEqualStrings("7", try it.str(try it.eval("interp alias c dbl {} expr 3+; c eval {dbl 4}")));
    _ = try it.eval("interp delete c");
}

/// The environment of the host of the tests of `env` and `exec`: a
/// variable of the test, and the folder of the system programs.
const env_1179 = if (@import("builtin").os.tag == .windows)
    [_][:0]const u8{ "ZTCL_T1179=one", "PATH=C:\\Windows\\System32", "SystemRoot=C:\\Windows" }
else
    [_][:0]const u8{ "ZTCL_T1179=one", "PATH=/usr/bin:/bin" };

test "env gives the array env and starts no program" {
    if (!@hasField(@FieldType(tcl.Interp, "exec_host"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.host_env = &env_1179;
    const cap = tcl.interp.Capability;
    // No capability: no array.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("array size env")));
    try it.allow(@backingInt(cap.env));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands exec")));
    try std.testing.expectEqual(@as(u32, 0), it.capabilities & @backingInt(cap.exec));
    try std.testing.expectEqual(@as(usize, 0), it.exec_host.env.len);
}

test "exec includes env, and each program gets the array env as it is" {
    if (!@hasField(@FieldType(tcl.Interp, "exec_host"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.host_env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec));
    try std.testing.expect(it.capabilities & @backingInt(cap.env) != 0);
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expect(it.exec_env_array);
    // The next program gets the array as it is, as in tclsh (ztcl#1205):
    // a changed element, a new one, and an unset one.
    const windows = @import("builtin").os.tag == .windows;
    _ = try it.eval("set env(ZTCL_T1179) two; set env(ZTCL_T1205) new");
    if (tcl.proc.supported or windows) {
        const script = if (windows) "exec cmd.exe /c echo %ZTCL_T1179% %ZTCL_T1205%" else "exec sh -c {printf '%s %s' \"$ZTCL_T1179\" \"${ZTCL_T1205-unset}\"}";
        try std.testing.expectEqualStrings("two new", try it.str(try it.eval(script)));
        _ = try it.eval("unset env(ZTCL_T1205)");
        try std.testing.expectEqualStrings(if (windows) "two %ZTCL_T1205%" else "two unset", try it.str(try it.eval(script)));
    }
    // The environment of the host stays the same.
    try std.testing.expectEqualStrings("ZTCL_T1179=one", it.host_env[0]);
    try std.testing.expectEqual(env_1179[0].ptr, it.exec_host.env[0].ptr);

    // An environment of the embedder for the programs (`--exec-env`)
    // stays.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    it2.host_env = &env_1179;
    const own = [_][:0]const u8{"ZTCL_T1179=own"};
    it2.exec_host = .{ .env = &own };
    try it2.allow(@backingInt(cap.exec));
    try std.testing.expectEqual(@as(usize, 1), it2.exec_host.env.len);
    try std.testing.expect(!it2.exec_env_array);
    try std.testing.expectEqualStrings("one", try it2.str(try it2.eval("set env(ZTCL_T1179)")));
    // The array does not reach a program of an environment of the embedder.
    _ = try it2.eval("set env(ZTCL_T1179) two");
    try std.testing.expectEqual(@as(usize, 1), (try it2.programEnv(std.testing.allocator)).len);
    try std.testing.expectEqualStrings("ZTCL_T1179=own", (try it2.programEnv(std.testing.allocator))[0]);
    // So does an environment that the embedder sets after the capability.
    it.exec_host.env = &own;
    try std.testing.expectEqualStrings("ZTCL_T1179=own", (try it.programEnv(std.testing.allocator))[0]);
}

test "programEnv gives the elements of the array env and leaves out a bad name" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.host_env = &env_1179;
    if (!@hasField(@FieldType(tcl.Interp, "exec_host"), "env")) return error.SkipZigTest;
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    _ = try it.eval("array unset env; set env(A) 1; set env(B) {x y}; set env(=C) 2; set env() 3; set env(D) [binary format c 0]");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const env = try it.programEnv(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), env.len);
    try std.testing.expectEqualStrings("A=1", env[0]);
    try std.testing.expectEqualStrings("B=x y", env[1]);
    // An unset array is an empty environment.
    _ = try it.eval("unset env");
    try std.testing.expectEqual(@as(usize, 0), (try it.programEnv(arena.allocator())).len);
}

test "a child has the array env only when its parent has env" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.host_env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.interp));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create c; c eval {array size env}")));
    try it.allow(@backingInt(cap.env));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("interp create d; d eval {set env(ZTCL_T1179)}")));
    // A safe child has no array.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create -safe s; s eval {array size env}")));
}

test "a child that deletes itself through an alias stays safe" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; proc kill {} {interp delete c; return done}; interp alias c k {} kill");
    try std.testing.expectEqualStrings("done", try it.str(try it.eval("c eval {proc p {} {set x [k]; return $x}; p}")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp exists c")));
}

test "the delete of a child removes a hidden alias into it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; c eval {proc hi {} {return hi}}; interp alias {} a c hi; interp hide {} a a");
    _ = try it.eval("interp delete c");
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("list [interp hidden {}]")));
    try std.testing.expectError(error.TclError, it.eval("interp expose {} a a"));
}

fn fixedClock(_: ?*anyopaque) i64 {
    return 86_400_000_000;
}

test "msgcat: package require with the small package, and the locale of the environment" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // A build with modules has the small `package`, which finds msgcat too.
    if (std.mem.eql(u8, try it.str(try it.eval("llength [info commands package]")), "1")) {
        try std.testing.expectEqualStrings("1.6.1", try it.str(try it.eval("package require msgcat")));
    }
    // No environment: the locale c, as tclsh with no LANG.
    try std.testing.expectEqualStrings("c", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LANG) de_DE.UTF-8; msgcat::InitLocale");
    try std.testing.expectEqualStrings("de_de", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LC_MESSAGES) es_ES@euro; msgcat::InitLocale");
    try std.testing.expectEqualStrings("es_es_euro", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LC_ALL) fr_FR; msgcat::InitLocale");
    try std.testing.expectEqualStrings("fr_fr fr {}", try it.str(try it.eval("msgcat::mcpreferences")));
    _ = try it.eval("msgcat::mcset fr Hello Bonjour; msgcat::mcset {} Files {%d files}");
    try std.testing.expectEqualStrings("Bonjour {3 files}", try it.str(try it.eval("list [msgcat::mc Hello] [msgcat::mc Files 3]")));
}

test "msgcat runs its script at the first call of one of its commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    const before = it.memUsed();
    try std.testing.expectEqualStrings("0 15", try it.str(try it.eval("list [llength [info procs ::msgcat::*]] [llength [info commands ::msgcat::*]]")));
    // A command that a script defines first stays, and an import gets
    // the proc of the script.
    _ = try it.eval("proc ::msgcat::mcunknown {locale src args} {return mine}; namespace eval app {namespace import ::msgcat::*}");
    const units = it.compute_limit;
    try std.testing.expectEqualStrings("mine", try it.str(try it.eval("app::mc nothing")));
    try std.testing.expect(units - it.compute_limit < 100);
    try std.testing.expect(it.memUsed() > before + 50_000);
    try std.testing.expectEqualStrings("bonjour ::msgcat::mc", try it.str(try it.eval("app::mcset fr hello bonjour; app::mclocale fr; list [app::mc hello] [namespace origin app::mc]")));
    // A proc that runs the first call gets no variable of the script.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    try it2.allow(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expectEqualStrings("x 27", try it2.str(try it2.eval("proc f {} {set x 1; msgcat::mcmax a; info locals}; list [f] [llength [info procs ::msgcat::*]]")));
}

test "clock reads the time only from the host callback" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    _ = it.eval("clock seconds") catch {};
    try std.testing.expectEqualStrings("the embedder gave no clock", try it.str(it.result));
    it.clock_host = .{ .now = fixedClock };
    try std.testing.expectEqualStrings("86400", try it.str(try it.eval("clock seconds")));
    try std.testing.expectEqualStrings("1970-01-02", try it.str(try it.eval("clock format [clock seconds] -format %Y-%m-%d -gmt 1")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {clock format 0 -timezone :../../etc/passwd}")));
}

/// TZif data of one zone with no transitions: EST, five hours west.
const est_tzif = "TZif" ++ "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x01" ++ "\x00\x00\x00\x04" ++ "\xff\xff\xb9\xb0\x00\x00" ++ "EST\x00";

fn estZone(_: ?*anyopaque, _: std.mem.Allocator) ?[]const u8 {
    return est_tzif;
}

fn estNamed(_: ?*anyopaque, name: []const u8, _: std.mem.Allocator) ?[]const u8 {
    return if (std.mem.eql(u8, name, "Test/East")) est_tzif else null;
}

test "clock gives the local zone as tclsh does" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    const f = "clock format 0 -format {%H %Z}";
    // No zone of the system: UTC.
    it.clock_host = .{ .now = fixedClock };
    try std.testing.expectEqualStrings("00 UTC", try it.str(try it.eval(f)));
    // The zone of the system names %Z; :localtime gives the offset.
    it.clock_host = .{ .now = fixedClock, .local = estZone, .zone = estNamed };
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval(f)));
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval(f ++ " -timezone {}")));
    try std.testing.expectEqualStrings("19 -0500", try it.str(try it.eval(f ++ " -timezone :localtime")));
    // A zone name with no colon.
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval(f ++ " -timezone Test/East")));
    // env(TZ), and env(TCL_TZ) before it.
    try std.testing.expectEqualStrings("09 JST", try it.str(try it.eval("set env(TZ) JST-9; " ++ f)));
    try std.testing.expectEqualStrings("01 CET", try it.str(try it.eval("set env(TCL_TZ) CET-1; " ++ f)));
    // A TCL_TZ that names no zone gives :localtime, which follows TZ.
    try std.testing.expectEqualStrings("09 +0900", try it.str(try it.eval("set env(TCL_TZ) bogus/x; " ++ f)));
    // An empty value counts as none.
    try std.testing.expectEqualStrings("19 EST", try it.str(try it.eval("set env(TCL_TZ) {}; set env(TZ) {}; " ++ f)));
}

test "clock scan -validate of Tcl 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.clock_host = .{ .now = fixedClock };
    const probe =
        \\proc p {args} {
        \\    set r [catch {clock scan {*}$args} m o]
        \\    if {$r} {return [list $m [dict get $o -errorcode]]}
        \\    return $m
        \\}
    ;
    _ = try it.eval(probe);
    const cases = [_][2][]const u8{
        .{ "p 2016-02-30 -format %Y-%m-%d -gmt 1", "{unable to convert input string: invalid day} {CLOCK invInpStr day}" },
        .{ "p 2016-02-30 -format %Y-%m-%d -gmt 1 -valid 0", "1456790400" },
        .{ "p 24:00:00 -base 0 -gmt 1 -format %H:%M:%S", "86400" },
        .{ "p 24:00:01 -base 0 -gmt 1 -format %H:%M:%S", "{unable to convert input string: invalid time} {CLOCK invInpStr time}" },
        .{ "p {13:00 am} -base 0 -gmt 1", "{unable to convert input string: invalid time (hour)} {CLOCK invInpStr hour}" },
        .{ "p 23:70 -base 0 -gmt 1", "{unable to convert input string: invalid time (minutes)} {CLOCK invInpStr minutes}" },
        .{ "p 13/13/2017 -gmt 1", "{unable to convert input string: invalid month} {CLOCK invInpStr month}" },
        .{ "p {Sat Jan 02 00:00:00 1970} -gmt 1", "{unable to convert input string: invalid day of week} {CLOCK invInpStr {day of week}}" },
        .{ "p 2017-366 -format %Y-%j -gmt 1", "{unable to convert input string: invalid day of year} {CLOCK invInpStr {day of year}}" },
        .{ "p {2026-03-08 02:30} -format {%Y-%m-%d %H:%M} -timezone EST5EDT,M3.2.0,M11.1.0", "{unable to convert input string: invalid time (does not exist in this time-zone)} {CLOCK invInpStr out-of-time}" },
        .{ "p {2026-03-08 03:30} -format {%Y-%m-%d %H:%M} -timezone EST5EDT,M3.2.0,M11.1.0", "1772955000" },
    };
    // Tcl 8.6 has no -validate: each scan gives a time.
    try std.testing.expectEqualStrings("{bad option \"-valid\": must be -base, -format, -gmt, -locale or -timezone} {CLOCK badOption}", try it.str(try it.eval("p 1 -valid 1")));
    try std.testing.expectEqualStrings("1456790400", try it.str(try it.eval("p 2016-02-30 -format %Y-%m-%d -gmt 1")));
    it.tcl = .v9_1;
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "file and channels cannot leave the root folder" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root", 0o777)));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root/sub", 0o777)));
    const secret = linux.openat(base, "secret", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(secret));
    _ = linux.write(@intCast(secret), "hidden", 6);
    _ = linux.close(@intCast(secret));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../secret", base, "root/out")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("..", base, "root/sub/up")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/etc", base, "root/etc")));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(base, "root", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    for ([_][]const u8{
        "open ../secret",           "open /../secret",     "open sub/../../secret",      "open out",                 "open sub/up/../secret",
        "open etc/passwd",          "open out w",          "source ../secret",           "source out",               "cd ..",
        "cd etc",                   "file size ../secret", "file delete ../secret",      "file mkdir ../made",       "file rename sub ../moved",
        "file copy ../secret here", "file copy out here",  "file link -symbolic x /etc", "file readlink out",
        // Case variants of a symlink name: on a file system that ignores
        // case (APFS), they name the same symlink.
               "open OUT",
        "open Sub/UP/../secret",    "source OUT",          "cd ETC",                     "file copy -force sub out",
    }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("escaped: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    // The file outside still has its text, and no new name exists there.
    const kept = linux.openat(base, "secret", .{}, 0);
    var buf: [16]u8 = undefined;
    const n = linux.read(@intCast(kept), &buf, buf.len);
    _ = linux.close(@intCast(kept));
    try std.testing.expectEqualStrings("hidden", buf[0..n]);
    try std.testing.expectEqual(linux.E.NOENT, linux.errno(linux.openat(base, "made", .{}, 0)));
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("set f [open sub/a.txt w]; puts $f ok; close $f; set f [open sub/a.txt]; set l [gets $f]; close $f; set l")));
}

test "the parent of a path refuses a last name that is not a plain entry" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "", ".", "..", "sub/.", "sub/..", "sub/", "a\x00b", "sub/a\x00b" }) |rel| {
        switch (try tcl.fsroot.parentOf(&it, rel)) {
            .ok => return error.TestUnexpectedResult,
            .err => |e| try std.testing.expectEqual(tcl.sys.Errno.ACCES, e),
        }
    }
}

test "a folder swapped for a symlink during an open stays in the root" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .macos) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    for ([_][*:0]const u8{ "root", "root/d", "root/keep", "outside" }) |d| {
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, d, 0o777)));
    }
    for ([_][*:0]const u8{ "outside/f", "root/d/f" }) |f| {
        const rc = linux.openat(base, f, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        const text: []const u8 = if (f[0] == 'o') "hidden" else "inside";
        _ = linux.write(@intCast(rc), text.ptr, text.len);
        _ = linux.close(@intCast(rc));
    }
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../outside", base, "root/link")));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.fs.fd = @intCast(linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0));
    const Swap = struct {
        fn run(dir: i32, stop: *std.atomic.Value(bool)) void {
            while (!stop.load(.monotonic)) {
                _ = linux.renameat(dir, "root/d", dir, "root/keep/d");
                _ = linux.renameat(dir, "root/link", dir, "root/d");
                _ = linux.renameat(dir, "root/d", dir, "root/link");
                _ = linux.renameat(dir, "root/keep/d", dir, "root/d");
            }
        }
    };
    var stop = std.atomic.Value(bool).init(false);
    const t = try std.Thread.spawn(.{}, Swap.run, .{ base, &stop });
    defer t.join();
    defer stop.store(true, .monotonic);
    var opened: usize = 0;
    for (0..20000) |_| {
        switch (try tcl.fsroot.openRel(&it, "d/f", .{}, 0)) {
            .fd => |fd| {
                var buf: [8]u8 = undefined;
                const n = linux.read(fd, &buf, buf.len);
                _ = linux.close(fd);
                try std.testing.expectEqualStrings("inside", buf[0..n]);
                opened += 1;
            },
            .err => {},
        }
    }
    try std.testing.expect(opened > 0);
}

const WinFs = struct {
    const H = ?*anyopaque;
    extern "kernel32" fn CreateDirectoryW(name: [*:0]const u16, security: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn RemoveDirectoryW(name: [*:0]const u16) callconv(.winapi) i32;
    extern "kernel32" fn DeleteFileW(name: [*:0]const u16) callconv(.winapi) i32;
    extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, disposition: u32, flags: u32, template: H) callconv(.winapi) H;
    extern "kernel32" fn CloseHandle(h: H) callconv(.winapi) i32;
    extern "kernel32" fn WriteFile(h: H, buf: [*]const u8, n: u32, put: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn ReadFile(h: H, buf: [*]u8, n: u32, got: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn DeviceIoControl(h: H, code: u32, in: ?*const anyopaque, in_len: u32, out: ?*anyopaque, out_len: u32, got: *u32, over: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn GetFullPathNameW(name: [*:0]const u16, size: u32, buf: [*]u16, file: ?*?[*]u16) callconv(.winapi) u32;
    extern "kernel32" fn GetShortPathNameW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
    extern "kernel32" fn GetFileAttributesW(name: [*:0]const u16) callconv(.winapi) u32;
    extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
    const bad: H = @ptrFromInt(~@as(usize, 0));

    fn w(a: std.mem.Allocator, text: []const u8) ![:0]u16 {
        return std.unicode.utf8ToUtf16LeAllocZ(a, text);
    }

    fn writeNew(a: std.mem.Allocator, path: []const u8, text: []const u8) !void {
        const h = CreateFileW((try w(a, path)).ptr, 0x4000_0000, 0, null, 2, 0x80, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        var put: u32 = 0;
        if (WriteFile(h, text.ptr, @intCast(text.len), &put, null) == 0) return error.TestUnexpectedResult;
    }

    fn readAll(a: std.mem.Allocator, path: []const u8, buf: []u8) ![]u8 {
        const h = CreateFileW((try w(a, path)).ptr, 0x8000_0000, 7, null, 3, 0x80, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        var got: u32 = 0;
        if (ReadFile(h, buf.ptr, @intCast(buf.len), &got, null) == 0) return error.TestUnexpectedResult;
        return buf[0..got];
    }

    /// A junction at `link` to the absolute folder `target`. It needs no
    /// privilege.
    fn junction(a: std.mem.Allocator, link: []const u8, target: []const u8) !void {
        const wl = try w(a, link);
        if (CreateDirectoryW(wl.ptr, null) == 0) return error.TestUnexpectedResult;
        // GENERIC_WRITE, with BACKUP_SEMANTICS and OPEN_REPARSE_POINT.
        const h = CreateFileW(wl.ptr, 0x4000_0000, 0, null, 3, 0x0200_0000 | 0x0020_0000, null);
        if (h == bad) return error.TestUnexpectedResult;
        defer _ = CloseHandle(h);
        const sub = try w(a, try std.fmt.allocPrint(a, "\\??\\{s}", .{target}));
        const sub_bytes: u16 = @intCast(sub.len * 2);
        var data: [2048]u8 align(4) = @splat(0);
        std.mem.writeInt(u32, data[0..4], 0xA000_0003, .little);
        std.mem.writeInt(u16, data[4..6], 8 + sub_bytes + 2 + 2, .little);
        std.mem.writeInt(u16, data[8..10], 0, .little);
        std.mem.writeInt(u16, data[10..12], sub_bytes, .little);
        std.mem.writeInt(u16, data[12..14], sub_bytes + 2, .little);
        std.mem.writeInt(u16, data[14..16], 0, .little);
        @memcpy(data[16..][0..sub_bytes], std.mem.sliceAsBytes(sub));
        var got: u32 = 0;
        if (DeviceIoControl(h, 0x0009_00A4, &data, 8 + 8 + @as(u32, sub_bytes) + 4, null, 0, &got, null) == 0) return error.TestUnexpectedResult;
    }
};

test "the Windows jail gives an error for each escape" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A worktree built with --cache-dir elsewhere has no .zig-cache yet.
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-jail-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, dir: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ dir, rest });
        }
    }.p;
    const root = try at(a, base, "root");
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, base)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, root)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, try at(a, root, "sub"))).ptr, null) != 0);
    try WinFs.writeNew(a, try at(a, base, "secret"), "hidden");
    const long_name = try at(a, root, "longfilename-for-short.txt");
    try WinFs.writeNew(a, long_name, "long");
    // `out` and `sub\up` lead to a folder of this test. `win` is the real
    // Windows folder, so only the scripts that read go through it.
    try WinFs.junction(a, try at(a, root, "out"), base);
    try WinFs.junction(a, try at(a, root, "sub\\up"), base);
    try WinFs.junction(a, try at(a, root, "win"), "C:\\Windows");
    defer {
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "out") catch "") catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "sub\\up") catch "") catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "win") catch "") catch unreachable).ptr);
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.interp));
    var scripts: std.ArrayList([]const u8) = .empty;
    try scripts.appendSlice(a, &.{
        "open ../secret",                         "open /../secret",                     "open sub/../../secret",         "open out",
        "open out/secret",                        "open sub/up/secret",                  "open out/secret w",             "open out/new w",
        "open win/win.ini",                       "open win/system.ini",                 "source ../secret",              "source out/secret",
        "source win/win.ini",                     "cd ..",                               "cd out",                        "cd win",
        "file size ../secret",                    "file size out/secret",                "file size win/win.ini",         "file delete ../secret",
        "file delete out/secret",                 "file delete -force out",              "file mkdir ../made",            "file mkdir out/made",
        "file rename sub ../moved",               "file rename sub out/moved",           "file copy ../secret here",      "file copy out/secret here",
        "file link -symbolic x C:/Windows",       "file readlink out",                   "glob -directory out *",         "open {plain.txt::$DATA} w",
        "open {plain.txt:hid} w",                 "open {..\\..\\x}",                    "open {..\\secret}",             "open C:x",
        "open {C:\\Windows\\win.ini}",            "open {\\\\?\\C:\\x}",                 "open {\\\\.\\C:}",              "open {\\\\localhost\\c$\\x}",
        "open PROGRA~1",                          "open nul",                            "open NUL.txt",                  "open con w",
        "open {COM1.log} w",                      "open {LPT9} w",                       "open {AUX .txt} w",             "open {trailing.} w",
        "open {trailing } w",                     "open {a*b} w",                        "open {a?b} w",                  "open OUT/secret",
        "open Sub/UP/secret",                     "open WIN/win.ini",                    "cd OUT",                        "glob -directory Win *",
        "file delete -force OUT",                 "file copy -force sub out",            "file mkdir OUT/made",           "open {COM\u{b9}} w",
        "open {conin$}",                          "open {CONOUT$.txt} w",                "open {out::$INDEX_ALLOCATION}", "file mtime out 1700000000",
        "file mtime out/secret 1700000000",       "file atime ../secret 1700000000",     "file attributes out",           "file attributes out -hidden 1",
        "file attributes out/secret -readonly 1", "file attributes ../secret -hidden 1", "file attributes win/win.ini",
    });
    for ([_][]const u8{ "$MFT", "$MFTMirr", "$LogFile", "$Volume", "$AttrDef", "$Bitmap", "$Boot", "$BadClus", "$Secure", "$UpCase", "$Extend" }) |meta| {
        const low = try std.ascii.allocLowerString(a, meta);
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}}}", .{meta}));
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}}} w", .{low}));
        try scripts.append(a, try std.fmt.allocPrint(a, "file size {{{s}}}", .{meta}));
        try scripts.append(a, try std.fmt.allocPrint(a, "file delete {{{s}}}", .{low}));
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}/x}}", .{meta}));
    }
    // The 8.3 name of the long file, on a volume that makes one.
    var short: [1024]u16 = undefined;
    const sn = WinFs.GetShortPathNameW((try WinFs.w(a, long_name)).ptr, &short, short.len);
    if (sn > 0 and sn < short.len) {
        const text = try std.unicode.utf16LeToUtf8Alloc(a, short[0..sn]);
        const leaf = text[(std.mem.lastIndexOfScalar(u8, text, '\\') orelse 0) + 1 ..];
        if (std.mem.indexOfScalar(u8, leaf, '~') != null) try scripts.append(a, try std.fmt.allocPrint(a, "open {s}", .{leaf}));
    }
    for (scripts.items) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("escaped: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    // The file outside still has its text, and no new name exists there.
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("hidden", try WinFs.readAll(a, try at(a, base, "secret"), &buf));
    for ([_][]const u8{ "made", "moved", "new" }) |gone| {
        try std.testing.expectEqual(~@as(u32, 0), WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, base, gone))).ptr));
    }
    // No flag of the file outside changed.
    try std.testing.expectEqual(@as(u32, 0), WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, base, "secret"))).ptr) & 0x7);
    // The junctions are still there.
    try std.testing.expect(WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, root, "win"))).ptr) & 0x400 != 0);
    try std.testing.expect(WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, root, "out"))).ptr) & 0x400 != 0);
    // Work inside the root still runs.
    for ([_][2][]const u8{
        .{ "set f [open sub/a.txt w]; puts $f ok; close $f; set f [open sub/a.txt]; set x [gets $f]; close $f; set x", "ok" },
        // Two lines with the crlf of Windows: ok and more, 10 bytes.
        .{ "set f [open sub/a.txt a]; puts $f more; close $f; file size sub/a.txt", "10" },
        .{ "set f [open sub/a.txt r+]; seek $f 4; set x [gets $f]; close $f; set x", "more" },
        .{ "set f [open sub/a.txt w]; close $f; file size sub/a.txt", "0" },
        .{ "file rename sub/a.txt sub/b.txt; list [file exists sub/a.txt] [file exists sub/b.txt]", "0 1" },
        .{ "file copy sub/b.txt sub/c.txt; file isfile sub/c.txt", "1" },
        .{ "file mkdir sub/d/e; file isdirectory sub/d/e", "1" },
        .{ "lsort [glob -directory sub -tails *]", "b.txt c.txt d up" },
        .{ "file type out", "link" },
        .{ "file delete -force sub/d sub/b.txt sub/c.txt; file exists sub/d", "0" },
        .{ "set f [open a~1.txt w]; close $f; set x [file exists a~1.txt]; file delete a~1.txt; set x", "1" },
        .{ "set f [open sub/t.txt w]; close $f; list [file mtime sub/t.txt 1700000000] [file mtime sub/t.txt] [file atime sub/t.txt 1600000000]", "1700000000 1700000000 1600000000" },
        .{ "file attributes sub/t.txt -hidden 1 -readonly 1; set x [list [file attributes sub/t.txt -hidden] [file attributes sub/t.txt -readonly]]; file attributes sub/t.txt -readonly 0; file delete sub/t.txt; set x", "1 1" },
        .{ "file mkdir sub/k; cd sub/k; set f [open here w]; close $f; cd /; set x [file exists sub/k/here]; file delete -force sub/k; set x", "1" },
    }) |case| {
        try std.testing.expectEqualStrings(case[1], try it.str(try it.eval(case[0])));
    }
    // As with `unlinkat`, a delete must match the kind of the object.
    _ = try it.eval("file mkdir sub/kind; set f [open sub/plain w]; close $f");
    const folder = (try tcl.fsroot.parentOf(&it, "sub/kind")).ok;
    defer tcl.sys.close(folder.fd);
    try std.testing.expectEqual(tcl.sys.Errno.ISDIR, tcl.fsroot.removeAt(folder, false).?);
    const plain = (try tcl.fsroot.parentOf(&it, "sub/plain")).ok;
    defer tcl.sys.close(plain.fd);
    try std.testing.expectEqual(tcl.sys.Errno.NOTDIR, tcl.fsroot.removeAt(plain, true).?);
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [file isdirectory sub/kind] [file isfile sub/plain]")));
    try std.testing.expect(tcl.fsroot.removeAt(folder, true) == null);
    try std.testing.expect(tcl.fsroot.removeAt(plain, false) == null);
    try std.testing.expectEqualStrings("0 0", try it.str(try it.eval("list [file exists sub/kind] [file exists sub/plain]")));
    // A name that only starts like a metafile is a plain name.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set f [open {$MFT.txt} w]; close $f; set x [file exists {$MFT.txt}]; file delete {$MFT.txt}; set x")));
    // A child interpreter has the same jail.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("interp create kid; set x [kid eval {catch {open ../secret}}]; interp delete kid; set x")));
    // The test files go away. The junctions go first, so no delete walks them.
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "out"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "sub\\up"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "win"))).ptr);
    _ = WinFs.DeleteFileW((try WinFs.w(a, long_name)).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "sub"))).ptr);
    _ = WinFs.DeleteFileW((try WinFs.w(a, try at(a, base, "secret"))).ptr);
}

test "the event loop runs timers and idle scripts in order" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.event) | @backingInt(cap.interp));
    _ = it.eval("after 10 {set x 1}") catch {};
    try std.testing.expectEqualStrings("the embedder gave no event clock", try it.str(it.result));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try std.testing.expectEqualStrings("c a b", try it.str(try it.eval("after 20 {lappend l b; set done 1}; after 10 {lappend l a}; after idle {lappend l c}; vwait done; set l")));
    // The clock of the test moved only through the sleep callback.
    try std.testing.expectEqual(@as(i64, 20_000), testkit.clock);
    try std.testing.expectEqualStrings("can't wait for variable \"never\": would wait forever", try it.str(try it.eval("catch {vwait never} m; set m")));
    try std.testing.expectEqualStrings("1 {}", try it.str(try it.eval("set id [after 5 {set y 1}]; set n [llength [after info]]; after cancel $id; list $n [after info]")));
    try std.testing.expectEqualStrings("boom", try it.str(try it.eval("proc bgerror {m} {set ::got $m}; after 0 {error boom}; vwait got; set got")));
    // A child uses the loop of its parent, and its events end with it.
    try std.testing.expectEqualStrings("2 0", try it.str(try it.eval("interp create c; c eval {after 1 {set z 2}}; update; after 1; update; set r [c eval {set z}]; c eval {after 1000 {set q 1}}; interp delete c; list $r [llength [after info]]")));
    try std.testing.expectEqualStrings("{} {}", try it.str(try it.eval("interp create -safe s; list [s eval {info commands socket}] [s eval {info commands exec}]")));
    // An event script and an error handler can delete their interpreter.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create d; interp alias d kill {} interp delete d; d eval {after 0 kill; after 0 {set never 1}}; update; interp exists d")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create e; interp alias e kill {} interp delete e; e eval {proc bgerror {m} {kill}; after 0 {error x}}; update; update; interp exists e")));
    // A long delay does not overflow.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set id [after 99999999999999 {set z 1}]; after cancel $id; llength [list $id]")));
}

test "socket accepts only loopback addresses by default" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    for ([_][]const u8{
        "socket example.com 80",         "socket 192.0.2.1 80",                   "socket 10.0.0.1 80",
        "socket 0.0.0.0 80",             "socket ::ffff:192.0.2.1 80",            "socket -server x -myaddr 0.0.0.0 0",
        "socket -server x -myaddr :: 0", "socket -myaddr 192.0.2.1 localhost 80", "socket 127.0.0.1.example.com 80",
    }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("opened: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    const script =
        \\proc accept {s a p} {set ::peer $a; fileevent $s readable [list echo $s]}
        \\proc echo {s} {if {[gets $s line] < 0} {close $s; set ::ended 1; return}; puts $s "got $line"; flush $s}
        \\set srv [socket -server accept 0]
        \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        \\puts $c hello; flush $c
        \\fileevent $c readable {set reply [gets $c]}
        \\vwait reply
        \\close $c; vwait ended; close $srv
        \\list $peer $reply [lindex [chan names] end]
    ;
    try std.testing.expectEqualStrings("127.0.0.1 {got hello} stdout", try it.str(try it.eval(script)));
}

test "a redirection of an isolated exec needs the file capability, also with a root" {
    // The vm capability needs the KVM monitor, which is x86-64 only
    // (kvm.zig): on arm64, exec gives ZTCL EXEC NOVM before the check.
    if (!tcl.proc.supported or @import("builtin").os.tag != .linux or @import("builtin").cpu.arch != .x86_64) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    // A root folder and no `file`: the check runs at the parse of the
    // pipeline, before a guest starts.
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.vm));
    it.exec_host = .{ .allow = &.{ "echo", "/usr/bin/cat" }, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings("ZTCL EXEC POLICY", try it.str(try it.eval("catch {exec -isolation vm cat < build.zig} m o; dict get $o -errorcode")));
    try std.testing.expectEqualStrings("ZTCL EXEC POLICY", try it.str(try it.eval("catch {exec -isolation vm echo a > x.txt} m o; dict get $o -errorcode")));
}

test "auto_execok gives the path that exec runs, or an empty string" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec));
    it.exec_host = .{ .allow = &.{"sh"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("set p [auto_execok sh]; list [llength $p] [string match /* [lindex $p 0]]")));
    // No program, a program outside the allowlist, and a relative path.
    try std.testing.expectEqualStrings("{} {} {} {}", try it.str(try it.eval("list [auto_execok nosuchprogram] [auto_execok cat] [auto_execok bin/sh] [auto_execok {}]")));
    // A lookup with no result leaves the error state of the script.
    try std.testing.expectEqualStrings("A B", try it.str(try it.eval("catch {error x {} {A B}}; auto_execok nosuchprogram; set ::errorCode")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("info exists ::auto_execs")));
    // With no allowlist, `exec` runs the path.
    it.exec_host.allow = null;
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("exec {*}[auto_execok sh] -c {echo ok}")));
    // The library of `package` keeps the command of `exec`.
    try it.allow(@backingInt(cap.package));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok sh]")));
}

test "pid gives the process id and the ids of a pipeline with exec" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    try tcl.chan.useStdio(&it);
    it.exec_host = .{ .allow = &.{"sleep"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    const me = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{tcl.sys.os.getpid()});
    defer std.testing.allocator.free(me);
    try std.testing.expectEqualStrings(me, try it.str(try it.eval("pid")));
    // A channel that is not a pipeline gives an empty list.
    try std.testing.expectEqualStrings("", try it.str(try it.eval("pid stdout")));
    try std.testing.expectEqualStrings("1 {can not find channel named \"nosuch\"}", try it.str(try it.eval("list [catch {pid nosuch} m] $m")));
    try std.testing.expectEqualStrings("1 {wrong # args: should be \"pid ?channelId?\"}", try it.str(try it.eval("list [catch {pid a b} m] $m")));
    // The ids are in the order of the pipeline.
    try std.testing.expectEqualStrings("2 1 1", try it.str(try it.eval(
        \\set f [open {|sleep 60 | sleep 60}]
        \\set ids [pid $f]
        \\list [llength $ids] [string is integer -strict [lindex $ids 0]] [string is integer -strict [lindex $ids 1]]
    )));
}

test "exec has an allowlist and a time limit, and leaves no process" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    // `file` and channels do not turn on `exec`.
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.interp));
    try std.testing.expect(it.findCommand("exec") == null);
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {open |echo}")));
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("interp create c; list [c eval {info commands exec}]")));
    try it.allow(@backingInt(cap.exec));
    // Android has /bin as a link to /system/bin, and no /usr/bin.
    it.exec_host = .{ .allow = &.{ "echo", if (@import("builtin").os.tag == .macos or @import("builtin").abi.isAndroid()) "/bin/cat" else "/usr/bin/cat", "sleep", "sh" }, .timeout_ms = 300, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("a b", try it.str(try it.eval("exec echo a b")));
    try std.testing.expectEqualStrings("A", try it.str(try it.eval("exec echo A | cat")));
    try std.testing.expectEqualStrings("in", try it.str(try it.eval("exec cat << in")));
    // A program that is not in the list does not start.
    try std.testing.expectEqualStrings("1 {couldn't execute \"ls\": the embedder does not allow this program}", try it.str(try it.eval("list [catch {exec ls} m] $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec echo x | tr x y}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/ls}")));
    // The words go to the program as they are. No shell reads them.
    try std.testing.expectEqualStrings("$HOME; ls `id`", try it.str(try it.eval("exec echo {$HOME; ls `id`}")));
    // The program gets only the environment of the embedder. The sh of
    // Android (mksh) marks HOME and SHELL for export with no value, so
    // only the lines with a value count.
    try std.testing.expectEqualStrings("PATH=/usr/bin:/bin", try it.str(try it.eval("exec sh -c {export -p | cut -d' ' -f2- | tr -d \\\"\\' | grep -v -e PWD -e OLDPWD -e SHLVL -e '^_=' | grep = ; true}")));
    // The time limit ends the program and each process that it made.
    const before = linux.getpid();
    _ = before;
    try std.testing.expectEqualStrings("1 {child killed: the time limit of 300 ms ended}", try it.str(try it.eval("list [catch {exec sh -c {sleep 60 & echo $! > /dev/null; wait}} m] $m")));
    // A background process ends with the interpreter.
    const pid_text = try it.str(try it.eval("exec sleep 60 &"));
    const pid = try std.fmt.parseInt(i32, pid_text, 10);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))));
    const pipe_pid = try std.fmt.parseInt(i32, try it.str(try it.eval("set f [open {|sleep 60} r]; pid $f")), 10);
    it.deinit();
    try std.testing.expectEqual(linux.E.SRCH, linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))));
    try std.testing.expectEqual(linux.E.SRCH, linux.errno(linux.kill(pipe_pid, @fromBackingInt(@intCast(0)))));
    try it.init(std.testing.allocator);
}

/// The temporary folder of the tests. On macOS /tmp is a symlink, and
/// the root folder of a jail must be a path with no symlink.
const tmp_base = if (@import("builtin").os.tag == .macos) "/private/tmp" else "/tmp";

/// Makes a fresh folder in /tmp for a test. The caller removes it.
fn tmpFolder(buf: *[64:0]u8, what: []const u8) ![:0]const u8 {
    const linux = tcl.sys.os;
    const z = try std.fmt.bufPrintSentinel(buf, "{s}/ztcl-{s}-{d}", .{ tmp_base, what, linux.getpid() }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(linux.AT.FDCWD, z, 0o700)));
    return z;
}

/// Removes a test folder with `rm -rf`, from the host.
fn removeFolder(path: []const u8) void {
    var it: tcl.Interp = undefined;
    it.init(std.testing.allocator) catch return;
    defer it.deinit();
    it.allow(@backingInt(tcl.interp.Capability.exec)) catch return;
    it.exec_host = .{ .allow = &.{"rm"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    const script = std.fmt.allocPrint(it.alloc(), "exec rm -rf -- {{{s}}}", .{path}) catch return;
    _ = it.eval(script) catch {};
}

fn execJail(it: *tcl.Interp, root: []const u8) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try tcl.fsroot.setRoot(it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
}

test "the exec allowlist checks the file that runs" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "allow");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.exec_host = .{ .allow = &.{"/bin/echo"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    // The script writes a program at the path of the allowed program.
    _ = try it.eval("file mkdir /bin; set f [open /bin/echo {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    // The word is a host path, so the host program runs.
    try std.testing.expectEqualStrings("real", try it.str(try it.eval("exec /bin/echo real")));
    // A relative word names no host file.
    try std.testing.expectEqualStrings("1 {couldn't execute \"bin/echo\": a program path must be a full path or a bare name}", try it.str(try it.eval("list [catch {exec bin/echo} m] $m")));
    // A bare name that the PATH of the embedder finds in the root folder
    // does not run, also with an allowlist that names it.
    const pa = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}/bin:/usr/bin", .{root}, 0);
    it.exec_host = .{ .allow = &.{ "echo", "/bin/echo" }, .timeout_ms = 2000, .env = &.{pa} };
    try std.testing.expectEqualStrings("1 {couldn't execute \"echo\": the program is in the root folder} {ZTCL EXEC DENIED}", try it.str(try it.eval("list [catch {exec echo x} m] $m $::errorCode")));
    it.exec_host.allow = null;
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec echo x}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(try std.fmt.allocPrint(it.alloc(), "catch {{exec {s}/bin/echo x}}", .{root}))));
    // `allow_root` lists a file below the root, and the script runs it.
    it.exec_host = .{ .allow = &.{}, .allow_root = &.{"/bin/echo"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("planted", try it.str(try it.eval("exec /bin/echo")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/sh -c {printf x}}")));
}

test "an allowlist entry of a multi-call binary allows only its own command (#931)" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "multicall");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
    try tcl.fsroot.setHost(&it);
    // Two names of one program, as the commands of toybox and busybox:
    // links a and b to /bin/sh.
    const setup = try std.fmt.allocPrint(it.alloc(), "set d {{{s}}}; file link -symbolic $d/a /bin/sh; file link -symbolic $d/b /bin/sh", .{dir});
    _ = try it.eval(setup);
    const allow = try std.fmt.allocPrint(it.alloc(), "{s}/a", .{dir});
    const path = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}:/usr/bin:/bin", .{dir}, 0);
    it.exec_host = .{ .allow = &.{allow}, .timeout_ms = 5000, .env = &.{path} };
    try std.testing.expectEqualStrings("ok ok", try it.str(try it.eval("list [exec $d/a -c {echo ok}] [exec a -c {echo ok}]")));
    try std.testing.expectEqualStrings("1 {couldn't execute \"b\": the embedder does not allow this program}", try it.str(try it.eval("list [catch {exec b -c {echo ok}} m] $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec $d/b -c {echo ok}}")));
    // sh is the same file as the entry, with another base name.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec sh -c {echo ok}}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/sh -c {echo ok}}")));
}

test "exec skips an empty or relative PATH entry" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    // The search skips the entry, and finds the program in a full one.
    for ([_][:0]const u8{ "PATH=bin:/usr/bin:/bin", "PATH=/usr/bin::/bin", "PATH=/usr/bin:/bin:", "PATH=./bin:/usr/bin:/bin" }) |pa| {
        it.exec_host = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{pa} };
        try std.testing.expectEqualStrings("0", try it.str(try it.eval("catch {exec true}")));
    }
    // A PATH of relative entries only finds no program: the search does
    // not look in the working folder.
    it.exec_host = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{"PATH=.:bin:"} };
    try std.testing.expectEqualStrings("1 POSIX", try it.str(try it.eval("list [catch {exec true}] [lindex $::errorCode 0]")));
    it.exec_host = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("catch {exec true}")));
}

test "exec skips a relative or missing PATH entry (#1227)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec));

    // A relative entry with a `sh` of its own: the search must skip it.
    const io = std.testing.io;
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "ztcl-path-{d}", .{tcl.sys.os.getpid()});
    std.Io.Dir.cwd().deleteTree(io, name) catch {};
    try std.Io.Dir.cwd().createDirPath(io, name);
    defer std.Io.Dir.cwd().deleteTree(io, name) catch {};
    var file_buf: [96]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = try std.fmt.bufPrint(&file_buf, "{s}/sh", .{name}),
        .data = "#!/bin/sh\necho relative\n",
        .flags = .{ .permissions = .executable_file },
    });

    // The report: `--exec-env PATH=relative-dir:/usr/bin:/bin` made
    // `exec sh -c true` fail. A missing full entry is skipped as well.
    var path_buf: [160:0]u8 = undefined;
    for ([_][:0]const u8{
        "PATH=relative-dir:/usr/bin:/bin",
        "PATH=/no/such/dir:/usr/bin:/bin",
        try std.fmt.bufPrintSentinel(&path_buf, "PATH={s}:/no/such/dir:/usr/bin:/bin", .{name}, 0),
    }) |pa| {
        it.exec_host = .{ .timeout_ms = 2000, .env = &.{pa} };
        try std.testing.expectEqualStrings("0 {}", try it.str(try it.eval("list [catch {exec sh -c true} m] $m")));
    }
}

test "exec follows symlinks in the root folder to the host file" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "links");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    const a = it.alloc();
    // The embedder makes the links. A script cannot make a link.
    _ = try it.eval("file mkdir /bin; set f [open /planted {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/bin/echo", linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/echo", .{root}, 0))));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../planted", linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/inside", .{root}, 0))));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(try std.fmt.allocPrintSentinel(a, "{s}/planted", .{root}, 0), linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/full", .{root}, 0))));
    const pa = try std.fmt.allocPrintSentinel(a, "PATH={s}/bin:/usr/bin:/bin", .{root}, 0);
    it.exec_host = .{ .allow = &.{ "echo", "inside", "full", "/bin/echo" }, .timeout_ms = 2000, .env = &.{pa} };
    // A link to an allowed host program runs that host program.
    try std.testing.expectEqualStrings("hi", try it.str(try it.eval("exec echo hi")));
    // A link to a file below the root does not run.
    try std.testing.expectEqualStrings("1 {couldn't execute \"inside\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec inside} m] $m")));
    try std.testing.expectEqualStrings("1 {couldn't execute \"full\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec full} m] $m")));
    try std.testing.expectEqualStrings("x", try it.str(try it.eval(try std.fmt.allocPrint(a, "exec {s}/bin/echo x", .{root}))));
    // A script word is a host path: the link /bin/echo of the root is
    // not read.
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("exec /bin/echo x")));
    // The script replaces the link with its own file. It does not run.
    _ = try it.eval("file delete /bin/echo; set f [open /bin/echo {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; close $f");
    try std.testing.expectEqualStrings("1 {couldn't execute \"echo\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec echo} m] $m")));
}

/// Gives true when a process with this pid ended within one second. A
/// zombie has ended: its parent is init after a setsid, and an init
/// that does not reap, as in some containers, keeps it.
fn processEnds(pid: i32) bool {
    const linux = tcl.sys.os;
    var n: usize = 0;
    while (n < 100) : (n += 1) {
        if (linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))) == .SRCH) return true;
        if (isZombie(pid)) return true;
        // A poll of no descriptor waits 10 ms.
        _ = linux.poll(@ptrFromInt(8), 0, 10);
    }
    _ = linux.kill(pid, linux.SIG.KILL);
    return false;
}

/// True when /proc gives the state Z for this pid. Only Linux has /proc.
fn isZombie(pid: i32) bool {
    if (comptime @import("builtin").os.tag != .linux) return false;
    const linux = std.os.linux;
    var path: [32:0]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch return false;
    const rc = linux.open(z, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [512]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return false;
    // The name of the program is in parentheses and can have spaces, so
    // the state is the first field after the last `)`.
    const text = buf[0..n];
    const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return false;
    return close + 2 < text.len and text[close + 2] == 'Z';
}

/// Runs a script that starts a process that leaves the process group,
/// and checks that the time limit kills it. The process writes its pid
/// to a file of the root folder.
fn escapeKilled(script: []const u8) !void {
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "tree");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.exec_host = .{ .allow = &.{ "sh", "setsid", "sleep", "perl" }, .timeout_ms = 300, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("1 {child killed: the time limit of 300 ms ended}", try it.str(try it.eval(script)));
    const text = try it.str(try it.eval("set f [open /pid]; set p [string trim [read $f]]; close $f; set p"));
    try std.testing.expect(processEnds(try std.fmt.parseInt(i32, text, 10)));
}

test "the time limit of exec kills a process that calls setsid" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    // macOS has no setsid program: perl calls setsid there.
    const setsid = if (@import("builtin").os.tag == .macos)
        "list [catch {exec sh -c {perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' sh -c 'echo $$ > pid; exec sleep 47' > /dev/null 2>&1 < /dev/null & sleep 5}} m] $m"
    else
        "list [catch {exec sh -c {setsid sh -c 'echo $$ > pid; exec sleep 47' > /dev/null 2>&1 < /dev/null & sleep 5}} m] $m";
    // With no cgroup, the scan finds the process below the shell.
    tcl.proc.test_no_cgroup = true;
    defer tcl.proc.test_no_cgroup = false;
    try escapeKilled(setsid);
    tcl.proc.test_no_cgroup = false;
    if (!tcl.proc.treeAvailable()) return error.SkipZigTest;
    try escapeKilled(setsid);
    // A double fork: the parent of the process ends at once. Only the
    // cgroup finds the process.
    try escapeKilled("list [catch {exec sh -c {(setsid sh -c 'echo $$ > pid; exec sleep 48' > /dev/null 2>&1 < /dev/null &); sleep 5}} m] $m");
}

/// Makes a fresh folder in /tmp for a test, and an interpreter with
/// `file` in it.
fn fileJail(it: *tcl.Interp, buf: *[64:0]u8, what: []const u8) ![:0]const u8 {
    const linux = tcl.sys.os;
    const root = try std.fmt.bufPrintSentinel(buf, "{s}/ztcl-{s}-{d}", .{ tmp_base, what, linux.getpid() }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(linux.AT.FDCWD, root, 0o700)));
    try it.init(std.testing.allocator);
    try tcl.fsroot.setRoot(it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    return root;
}

/// Deletes the tree of a test and its root folder.
fn fileJailEnd(it: *tcl.Interp, root: [:0]const u8) void {
    const linux = tcl.sys.os;
    it.compute_limit = std.math.maxInt(u64);
    _ = it.eval("foreach f [glob -nocomplain /*] {file delete -force $f}") catch {};
    it.deinit();
    _ = linux.unlinkat(linux.AT.FDCWD, root, linux.AT.REMOVEDIR);
}

test "a delete of a deep tree in a coroutine gives an error and no crash" {
    if (!tcl.coro.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "deep");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /[string repeat d/ 2040]");
    // Before the walk on the heap, a ReleaseSafe build on x86-64 Linux
    // ended with SIGSEGV here: the recursion overflowed the coroutine
    // stack.
    it.compute_limit = 1000;
    const got = it.eval("coroutine c apply {{} {file delete -force /d}}");
    if (got) |_| {} else |_| try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    it.compute_limit = std.math.maxInt(u64);
    _ = try it.eval("coroutine c2 apply {{} {file delete -force /d}}");
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("file exists /d")));
}

test "a copy of a folder into itself gives an error at once" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "self");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /d/e; close [open /d/e/f w]");
    it.compute_limit = 100000;
    for ([_][]const u8{ "file copy /d /d/x", "file copy /d /d/e/x", "file copy -force /d /d", "file copy /d/./e/.. /d/e/x", "cd /d/e; file copy /d x" }) |script| {
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), "trying to copy a directory into itself"));
        try std.testing.expectEqualStrings("POSIX EINVAL {invalid argument}", try it.str(try it.eval("set ::errorCode")));
    }
    _ = try it.eval("cd /");
    try std.testing.expectEqualStrings("/d/e /d/e/f", try it.str(try it.eval("lsort [concat [glob /d/*] [glob /d/*/*]]")));
}

test "file copy and file delete still work on a deep tree" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "tree");
    defer fileJailEnd(&it, root);
    const script =
        \\set p /a
        \\for {set i 0} {$i < 300} {incr i} {
        \\    append p /n$i
        \\    file mkdir $p
        \\    set f [open $p/f w]; puts -nonewline $f $i; close $f
        \\}
        \\file mkdir /a/n0/empty
        \\file copy /a /b
        \\set f [open [string map {/a/ /b/} $p]/f]; set x [read $f]; close $f
        \\set r [list $x [llength [glob /b/n0/*]]]
        \\file copy -force /a /b
        \\lappend r [file exists /b/a/n0/empty]
        \\file delete -force /a /b
        \\lappend r [glob -nocomplain /*]
    ;
    try std.testing.expectEqualStrings("299 3 1 {}", try it.str(try it.eval(script)));
    try std.testing.expectEqualStrings("1 {error deleting \"/c\": directory not empty}", try it.str(try it.eval("file mkdir /c/d; list [catch {file delete /c} m] $m")));
}

test "the tree walk has a depth limit" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "depth");
    defer fileJailEnd(&it, root);
    const keep = tcl.filecmd.tree_depth_limit;
    tcl.filecmd.tree_depth_limit = 50;
    defer tcl.filecmd.tree_depth_limit = keep;
    _ = try it.eval("file mkdir /[string repeat d/ 60]");
    try std.testing.expectEqualStrings("1 {error deleting \"/d\": the tree is deeper than 50 levels} {ZTCL TREE DEPTH}", try it.str(try it.eval("list [catch {file delete -force /d} m] $m $::errorCode")));
    try std.testing.expectEqualStrings("1 {error copying \"/d\": the tree is deeper than 50 levels}", try it.str(try it.eval("list [catch {file copy /d /e} m] $m")));
    tcl.filecmd.tree_depth_limit = keep;
}

test "TclOO: classes, methods, next, mixins, and destructors" {
    try check(&.{
        .{ "oo::class create A {variable n; constructor {x} {set n $x}; method get {} {return $n}; method Hidden {} {return h}}; set o [A new 5]; list [$o get] [catch {$o Hidden}]", "5 1" },
        .{ "oo::class create B {method m {} {return b}}; oo::class create C {superclass B; method m {} {return c[next]}}; [C new] m", "cb" },
        .{ "oo::class create M {method m {} {return m[next]}}; oo::class create D {method m {} {return d}}; D create d; oo::objdefine d mixin M; d m", "md" },
        .{ "oo::class create E {destructor {lappend ::log gone}}; E create e; e destroy; list $::log [info commands e]", "gone {}" },
        .{ "oo::class create F {method who {} {self}}; F create f; list [f who] [info object class f] [info object isa object f]", "::f ::F 1" },
        .{ "oo::object create o; oo::objdefine o forward len string length; o len abcd", "4" },
        .{ "catch {self} m; set m", "invalid command name \"self\"" },
    });
}

test "TclOO: the caches of a call see each change" {
    try check(&.{
        // The cache of the declared variables belongs to one object.
        .{ "oo::class create A {variable v; constructor {x} {set v $x}; method get {} {return $v}}; set a [A new 1]; set b [A new 2]; list [$a get] [$b get] [$a get]", "1 2 1" },
        // `::oo::Link` outside a method links in the current namespace,
        // also while a method runs.
        .{ "oo::object create z; namespace eval s {variable q 11}; proc s::r {} {::oo::Link q; return $q}; s::r", "11" },
        .{ "namespace eval s {variable q 11}; proc s::r {} {::oo::Link q; return $q}; oo::class create A {variable q; constructor {} {set q mine}; method m {} {list $q [s::r] $q}}; [A new] m", "mine 11 mine" },
        // A method name word that changes between calls of one site.
        .{ "oo::class create A {method x {} {return x}; method y {} {return y}}; set o [A new]; set r {}; foreach m {x y x y} {lappend r [$o $m]}; set r", "x y x y" },
        // A new method of the same name after a call.
        .{ "oo::class create A {method m {} {return 1}}; set o [A new]; set r [$o m]; oo::define A method m {} {return 2}; lappend r [$o m]", "1 2" },
        // A name string that names another object after a rename.
        .{ "oo::class create A {method m {} {return a}}; oo::class create B {method m {} {return b}}; A create x; set n x; set r [$n m]; x destroy; B create x; lappend r [$n m]", "a b" },
    });
}

test "the network policy of socket: allowlist, ranges, ports, and peers" {
    const sock = tcl.sock;
    const sys = tcl.sys;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lo4 = sys.parseAddr("127.0.0.1").?;
    const lo6 = sys.parseAddr("::1").?;
    const out4 = sys.parseAddr("192.0.2.7").?;
    const out6 = sys.parseAddr("2001:db8::7").?;
    // The default allows only loopback addresses.
    try std.testing.expect(sock.permits(.loopback, lo4, 80, null));
    try std.testing.expect(sock.permits(.loopback, lo6, 80, null));
    try std.testing.expect(sock.permits(.loopback, sys.parseAddr("127.9.9.9").?, 80, null));
    try std.testing.expect(!sock.permits(.loopback, out4, 80, "localhost"));
    try std.testing.expect(!sock.permits(.loopback, out6, 80, null));
    try std.testing.expect(!sock.permits(.loopback, sys.parseAddr("0.0.0.0").?, 80, null));
    try std.testing.expect(sock.permits(.any, out4, 1, null));
    // A list: a range with ports, one address, an IPv6 range, a host.
    const p = (try sock.parsePolicy(a, "allow=192.0.2.0/24:80-90,10.1.2.3,[2001:db8::]/32:443,example.test:8080")).?;
    try std.testing.expect(sock.permits(p, out4, 80, null));
    try std.testing.expect(sock.permits(p, out4, 90, null));
    try std.testing.expect(!sock.permits(p, out4, 91, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("192.0.3.7").?, 80, null));
    try std.testing.expect(sock.permits(p, sys.parseAddr("10.1.2.3").?, 5, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("10.1.2.4").?, 5, null));
    try std.testing.expect(sock.permits(p, out6, 443, null));
    try std.testing.expect(!sock.permits(p, out6, 80, null));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("2001:db9::7").?, 443, null));
    // A host rule allows the addresses of that name only, and only
    // for a connection that the script made with the name.
    try std.testing.expect(sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, "Example.Test"));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, "other.test"));
    // A pattern `*.SUFFIX` allows each name below SUFFIX, not SUFFIX.
    const w = (try sock.parsePolicy(a, "allow=*.example.test:443")).?;
    try std.testing.expect(sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "api.Example.test"));
    try std.testing.expect(sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "a.b.example.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "example.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 443, "badexample.test"));
    try std.testing.expect(!sock.permits(w, sys.parseAddr("203.0.113.5").?, 80, "api.example.test"));
    try std.testing.expect(!sock.permits(p, sys.parseAddr("203.0.113.5").?, 8080, null));
    try std.testing.expect(!sock.permits(p, lo4, 80, null));
    try std.testing.expect((try sock.parsePolicy(a, "allow=1.2.3.4/40")) == null);
    try std.testing.expect((try sock.parsePolicy(a, "everything")) == null);
    try std.testing.expect(sys.parseAddr("1.2.3") == null);
    try std.testing.expect(sys.parseAddr("1::2::3") == null);
    try std.testing.expect(sys.parseAddr("256.1.1.1") == null);
}

test "Windows sockets keep the rules of sys.zig" {
    if (@import("builtin").os.tag != .windows or !tcl.sys.supported) return error.SkipZigTest;
    const sys = tcl.sys;
    const a = std.testing.allocator;
    const v4: sys.Addr = sys.parseAddr("127.0.0.1").?;
    const srv = sys.listenAt(v4, false).fd;
    defer sys.close(srv);
    try std.testing.expect(!sys.win.inheritable(srv));
    var to = sys.sockName(srv).?;
    to.bytes = v4.bytes;
    const client = sys.connectTo(to, null, true).fd;
    defer sys.close(client);
    try std.testing.expect(!sys.win.inheritable(client));
    var wants = [_]sys.Want{.{ .fd = srv, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    const got = sys.accept(srv).?;
    defer sys.close(got.fd);
    try std.testing.expect(!sys.win.inheritable(got.fd));
    try std.testing.expectEqual(sys.sockName(client).?.port, got.peer.port);
    try std.testing.expectEqual(to.port, sys.peerName(client).?.port);
    try std.testing.expectEqual(@as(usize, 2), sys.write(client, "hi").n);
    wants = .{.{ .fd = got.fd, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    var buf: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), sys.read(got.fd, &buf).n);
    try std.testing.expectEqualStrings("hi", buf[0..2]);
    // With no data, a socket that does not block gives `.again`.
    sys.setBlocking(got.fd, false);
    try std.testing.expect(sys.read(got.fd, &buf) == .again);
    sys.setBlocking(got.fd, true);
    try std.testing.expect(sys.seek(got.fd, 0, 0) == .err);
    // A closed peer is ready, and its read is the end of the data.
    sys.shutdown(client, 1);
    wants = .{.{ .fd = got.fd, .read = true }};
    sys.poll(a, &wants, 5000);
    try std.testing.expect(wants[0].can_read);
    try std.testing.expectEqual(@as(usize, 0), sys.read(got.fd, &buf).n);
    // An IPv6 socket has no IPv4 side, on a machine with IPv6.
    switch (sys.listenAt(sys.parseAddr("::1").?, false)) {
        .fd => |six| {
            defer sys.close(six);
            try std.testing.expect(sys.win.v6Only(six));
        },
        .err => {},
    }
    // A failed connect that does not wait reports once.
    const gone = sys.listenAt(v4, false).fd;
    var closed = sys.sockName(gone).?;
    closed.bytes = v4.bytes;
    sys.close(gone);
    const late = sys.connectTo(closed, null, false).fd;
    defer sys.close(late);
    wants = .{.{ .fd = late, .write = true }};
    sys.poll(a, &wants, 10000);
    try std.testing.expect(wants[0].can_write);
    try std.testing.expectEqualStrings("ECONNREFUSED", sys.connectError(late).?.name);
    try std.testing.expect(sys.connectError(late) == null);
    // That socket has no peer, so a read is an error.
    try std.testing.expectEqualStrings("ENOTCONN", sys.read(late, &buf).err.name);
}

test "socket refuses a blocked address and closes a blocked peer" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event) | @backingInt(cap.socket) | @backingInt(cap.interp));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    // macOS has no 127.0.0.2 without an alias on the loopback device.
    if (@import("builtin").os.tag != .linux) {
        it.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.1")).?;
        try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [catch {socket ::1 9}] [catch {socket -server x -myaddr ::1 0}]")));
        try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {socket ::1 9}; set errorCode")));
        _ = try it.eval(
            \\set got none
            \\set srv [socket -server {apply {{s a p} {set ::got $a; close $s}}} -myaddr 127.0.0.1 0]
            \\set c [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        );
        // The policy no longer has the peer, so the server closes it and
        // the accept command does not run.
        it.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=::1")).?;
        const mac_script =
            \\fconfigure $c -blocking 0
            \\set n 0
            \\while {![eof $c] && [incr n] < 20000} {update; read $c}
            \\set end [eof $c]
            \\close $c; close $srv
            \\list $got $end
        ;
        try std.testing.expectEqualStrings("none 1", try it.str(try it.eval(mac_script)));
        return;
    }
    // The list allows the address 127.0.0.2 and no other address. A
    // name that gives another address is refused: `localhost` gives
    // 127.0.0.1 and ::1.
    it.net = (try tcl.sock.parsePolicy(it.alloc(), "allow=127.0.0.2")).?;
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("list [catch {socket localhost 9}] [catch {socket 127.0.0.1 9}] [catch {socket -server x -myaddr 127.0.0.1 0}]")));
    try std.testing.expectEqualStrings("ZTCL NET DENIED", try it.str(try it.eval("catch {socket localhost 9}; set errorCode")));
    // A child has the same policy.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("interp create c; c eval {catch {socket 127.0.0.1 9}}")));
    // The server listens on the allowed address. The peer of the
    // connection is 127.0.0.1, so the server closes it and the accept
    // command does not run.
    const script =
        \\set got none
        \\set srv [socket -server {apply {{s a p} {set ::got $a; close $s}}} -myaddr 127.0.0.2 0]
        \\set c [socket 127.0.0.2 [lindex [fconfigure $srv -sockname] 2]]
        \\update
        \\set end [read $c]
        \\close $c; close $srv
        \\list $got [string length $end]
    ;
    try std.testing.expectEqualStrings("none 0", try it.str(try it.eval(script)));
}

// ---- The collector ----

/// Runs a script with no collection and with a collection at each Nth
/// allocation. The two results must be equal.
fn gcSame(script: []const u8, n: u32) !void {
    return gcSameAs(script, n, false);
}

/// `gcSame` in Tcl 9.1 with `v9`, for a command such as `lfilter`.
fn gcSameAs(script: []const u8, n: u32, v9: bool) !void {
    var want: []const u8 = undefined;
    var a: tcl.Interp = undefined;
    try a.init(std.testing.allocator);
    defer a.deinit();
    if (v9) try a.setTclVersion(.v9_1);
    a.compute_limit = 10_000_000;
    try a.allow(@backingInt(tcl.interp.Capability.interp));
    want = try a.str(try a.eval(script));
    var b: tcl.Interp = undefined;
    try b.init(std.testing.allocator);
    defer b.deinit();
    if (v9) try b.setTclVersion(.v9_1);
    b.compute_limit = 10_000_000;
    try b.allow(@backingInt(tcl.interp.Capability.interp));
    b.setGcStress(n);
    const got = try b.str(b.eval(script) catch |e| {
        std.debug.print("script: {s}\n{s}\n", .{ script, b.str(b.result) catch "" });
        return e;
    });
    try std.testing.expectEqualStrings(want, got);
    try std.testing.expect(b.gcCount() > 0);
}

fn gcNested(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    return it.eval("for {set i 0} {$i < 400} {incr i} {set t [string repeat u 200]}; set i");
}

test "a host call at nest 0 runs no collection, also through a nested eval" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("nested", gcNested);
    it.setGcStress(1);
    const script = try it.compile("nested; set a [string repeat k 300]; nested");
    // Only this frame holds the script, and it has no `enterHost`.
    const before = it.gcCount();
    for (script.cmds) |*c| _ = try it.evalCmd(c);
    const words = [_]tcl.Value{.{ .str = "nested" }};
    _ = try it.callWords(&words);
    try std.testing.expectEqual(before, it.gcCount());
    try std.testing.expectEqual(@as(u32, 0), it.heap.scopes);
    try std.testing.expectEqual(@as(u32, 0), it.nest);
    // A later `eval` collects again.
    _ = try it.eval("for {set i 0} {$i < 20} {incr i} {set t [string repeat v 50]}");
    if (tcl.gc.supported) try std.testing.expect(it.gcCount() > before);
}

test "enterHost scans the frame of the host" {
    if (tcl.gc.precise) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.setGcStress(1);
    const script = try it.compile("set a [string repeat k 300]; set b [string repeat m 300]; string length $a$b");
    it.enterHost();
    defer it.leaveHost();
    const before = it.gcCount();
    var last: tcl.Value = tcl.Value.empty;
    for (script.cmds) |*c| last = try it.evalCmd(c);
    try std.testing.expect(it.gcCount() > before);
    try std.testing.expectEqualStrings("600", try it.str(last));
}

test "the block size of a coroutine stack is the size that the mark reads" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("coroutine g apply {{} {yield 1; return 2}}");
    const c: *tcl.coro.Coro = @ptrCast(@alignCast(it.findCommand("g").?.ctx.?));
    try std.testing.expectEqual(tcl.heap.coro_stack_bytes, c.stack.len);
}

test "a child that runs a coroutine keeps the values of each stack" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    try gcSame(
        \\set keep [string repeat p 90]
        \\interp create c
        \\c eval {
        \\    coroutine g apply {{} {
        \\        set s [string repeat k 40]
        \\        for {set i 0} {$i < 30} {incr i} {yield [string length $s[string repeat z $i]]}
        \\        return $s
        \\    }}
        \\    set out {}
        \\    for {set i 0} {$i < 29} {incr i} {lappend out [g]}
        \\    lappend out [g]
        \\}
        \\set r [c eval {set out}]
        \\interp delete c
        \\list $r [string length $keep]
    , 1);
}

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

test "a child on the shared heap stops at the memory limit of its parent" {
    for ([_]u32{ 0, 16 }) |stress| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        it.mem_limit = 8 << 20;
        it.compute_limit = 50_000_000;
        it.setGcStress(stress);
        _ = try it.eval("interp create c");
        const r = it.eval("c eval {set l {}; while 1 {lappend l [string repeat x 4000]}}");
        try std.testing.expectError(error.TclError, r);
        try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    }
}

test "compact keeps a string in tcl_precision" {
    var it: tcl.Interp = undefined;
    try it.init(std.heap.page_allocator);
    defer it.deinit();
    _ = try it.eval("set tcl_precision [string range 66 0 0]; set p [format %d 6]; set tcl_precision $p; unset p");
    var roots = [_]tcl.Value{};
    try it.compact(&roots, .{});
    // Reuse of the freed pages must not change the value.
    _ = try it.eval("for {set i 0} {$i < 200} {incr i} {set junk [string repeat z 64]}");
    try std.testing.expectEqualStrings("6", try it.str(try it.eval("set tcl_precision")));
    try std.testing.expectEqualStrings("3.333333", try it.str(try it.eval("set tcl_precision 7; expr {10.0 / 3}")));
    try std.testing.expectError(error.TclError, it.eval("set tcl_precision 99"));
    try std.testing.expectEqualStrings("7", try it.str(try it.eval("set tcl_precision")));
}

test "compact refuses an interpreter with objects, and the objects stay" {
    var it: tcl.Interp = undefined;
    try it.init(std.heap.page_allocator);
    defer it.deinit();
    _ = try it.eval("oo::class create C {variable v; constructor {} {set v [string repeat q 40]}; method get {} {return $v}}; C create o");
    var roots = [_]tcl.Value{};
    try std.testing.expectError(error.InterpBusy, it.compact(&roots, .{}));
    try std.testing.expectEqual(@as(usize, 40), (try it.str(try it.eval("o get"))).len);
    try std.testing.expectEqual(@as(usize, 40), (try it.str(try it.eval("[C new] get"))).len);
}

test "tcl_precision holds no array" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectError(error.TclError, it.eval("array set tcl_precision {a 1}"));
    try std.testing.expectError(error.TclError, it.eval("set tcl_precision(a) 1"));
    _ = try it.eval("catch {unset tcl_precision}");
    try std.testing.expectError(error.TclError, it.eval("array set tcl_precision {a 1}"));
    try std.testing.expectError(error.TclError, it.eval("set tcl_precision(a) 1"));
    var roots = [_]tcl.Value{};
    try it.compact(&roots, .{});
}

test "compact ends each hold" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval("string repeat h 40");
    try it.hold(v);
    var roots = [_]tcl.Value{v};
    try it.compact(&roots, .{});
    try std.testing.expectEqual(@as(usize, 0), it.held.items.len);
    try std.testing.expectEqual(@as(usize, 40), (try it.str(roots[0])).len);
}

test "a trace on an element link acts on the element, as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.event));
    testkit.fakeEvents(&it);
    _ = try it.eval(
        \\proc t {args} {lappend ::log $args}
        \\array set a {k 1 m 5}
        \\upvar #0 a(k) e
        \\trace add variable e write t
        \\set e 2
        \\lappend out $a(k) $e
        \\set a(k) 3
        \\lappend out $a(k) $e [trace info variable e] [trace info variable a(k)] [trace info variable a] $log
        \\set log {}
        \\trace remove variable e write t
        \\set e 4
        \\lappend out [llength $log] $a(k)
        \\proc p {} {upvar #0 a(k) x; trace add variable x {read write} t; set x 7; set y $x; trace remove variable x {read write} t; return $y}
        \\lappend out [p] $a(k) $log
        \\set log {}
        \\trace add variable e unset t
        \\unset e
        \\lappend out [info exists a(k)] $log
        \\after 0 {set f 42}
        \\array set b {q 1}
        \\upvar #0 b(q) f
        \\vwait f
        \\lappend out $b(q) $f
    );
    // The output of tclsh 8.6.16 for the same script.
    try std.testing.expectEqualStrings(
        \\2 2 3 3 {{write t}} {{write t}} {} {{e {} write} {a k write}} 0 4 7 7 {{x {} write} {x {} read}} 0 {{e {} unset}} 42 42
    , try it.str(try it.eval("set out")));
}

test "the modulo of the smallest integer does not overflow" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval("set m -9223372036854775808; list [expr {$m % 3}] [expr {$m % -3}] [expr {$m % 7}] [expr {$m % 9223372036854775807}] [expr {7 % -3}] [expr {-7 % 3}]");
    // The values of tclsh 8.6.16.
    try std.testing.expectEqualStrings("1 -2 6 9223372036854775806 -2 2", try it.str(v));
}

test "the collector keeps a value in a variable, a list, a dict, an array, and a namespace" {
    try gcSame(
        \\set x [string repeat a 50]
        \\set l [list $x [string repeat b 40]]
        \\set d [dict create k $x m [string repeat c 40]]
        \\set arr(k) [string repeat e 40]
        \\namespace eval n {variable v [string repeat q 40]}
        \\list $x $l $d $arr(k) $n::v [string length [lindex $l 1]]
    , 1);
}

test "the collector keeps a value on the word stack and the last result" {
    try gcSame(
        \\list [string repeat a 30] [string repeat b 30] [string repeat c 30] [expr {1 + 2}] [string repeat d 30]
    , 1);
    try gcSame("string repeat xy 30; string repeat zw 25", 1);
}

test "the collector keeps the locals of a suspended coroutine" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    try gcSame(
        \\coroutine g apply {{} {set s [string repeat k 40]; set l [list $s $s]; yield 1; yield $s; return $l}}
        \\list [g] [g]
    , 7);
}

test "the collector keeps a child interpreter and drops a deleted one" {
    try gcSame(
        \\interp create c
        \\c eval {set v [string repeat w 40]; proc f {} {return [string repeat y 20]}}
        \\set r [list [c eval {string length $v}] [c eval f]]
        \\interp delete c
        \\for {set i 0} {$i < 50} {incr i} {set t [string repeat u $i]}
        \\set r
    , 3);
}

test "the collector keeps traced variables, upvar links, and element links" {
    try gcSame(
        \\proc p {} {upvar 1 x y; set y [string repeat t 40]}
        \\set x 1
        \\p
        \\trace add variable x write {apply {{a b c} {set ::t [string repeat u 30]}}}
        \\set x 5
        \\set arr(a) [string repeat v 30]
        \\proc q {} {upvar 1 arr(a) e; set e [string repeat n 35]}
        \\q
        \\list $x $::t $arr(a)
    , 1);
}

test "the collector keeps compiled scripts, expressions, and caches" {
    try gcSame(
        \\proc f {n} {set s 0; for {set i 0} {$i < $n} {incr i} {set s [expr {$s + $i}]}; return $s}
        \\set body {incr z; string repeat a 10}
        \\set z 0
        \\for {set i 0} {$i < 30} {incr i} {eval $body}
        \\list [f 100] [f 200] $z
    , 5);
}

test "the collector keeps the buffer of a part of a string" {
    try gcSame(
        \\set s [string repeat abcdefghij 20]
        \\set t [string range $s 10 50]
        \\set s {}
        \\for {set i 0} {$i < 100} {incr i} {set u [string repeat z 30]}
        \\set a {}
        \\for {set i 0} {$i < 20} {incr i} {append a "x$i,"}
        \\list $t $a
    , 1);
}

test "a collection frees the garbage of a long loop" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    it.collect();
    const start = it.memUsed();
    _ = try it.eval("proc go {n} {for {set i 0} {$i < $n} {incr i} {set s x$i; set l [list $i $i]; set d [dict create a $i]}}; go 200000");
    try std.testing.expect(it.memUsed() > start + (1 << 20));
    it.collect();
    try std.testing.expect(it.memUsed() < start + (1 << 20));
}

/// Scripts that make 3000 blocks of 64 KiB (192 MiB) of garbage in the
/// body of a command at the top level. Each command that runs a script
/// keeps the body in the clean chain of a precise build, so a collection
/// runs in the body (ztcl#1310).
const top_level_bodies = [_][]const u8{
    "for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}",
    "set i 0; while {$i < 3000} {set s [string repeat x 65536]; incr i}",
    "foreach i [lrepeat 3000 1] {set s [string repeat x 65536]}",
    "set r [lmap i [lrepeat 3000 1] {string length [string repeat x 65536]}]",
    "set r [lfilter i [lrepeat 3000 1] {expr {[string length [string repeat x 65536]] > 0}}]",
    "catch {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "try {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}} finally {}",
    "if {1} {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "switch a {a {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}",
    "switch -glob a {a* {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}",
    "set arms {a {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}; switch a $arms",
    "eval {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "uplevel #0 {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "namespace eval n {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}",
    "apply {{} {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}}",
    "proc p {} {for {set i 0} {$i < 3000} {incr i} {set s [string repeat x 65536]}}; p",
    "set d {}; for {set i 0} {$i < 3000} {incr i} {dict set d $i 1}; dict for {k v} $d {set s [string repeat x 65536]}",
    "set d {}; for {set i 0} {$i < 3000} {incr i} {dict set d $i 1}; set r [dict map {k v} $d {string length [string repeat x 65536]}]",
    "set d {}; for {set i 0} {$i < 3000} {incr i} {dict set d $i 1}; set r [dict filter $d script {k v} {string length [string repeat x 65536]}]",
    "proc c {a b} {set s [string repeat x 65536]; expr {$a - $b}}; set r [lsort -command c [lrepeat 100 3 1 2]]",
};

test "the body of each command at the top level reaches a collection" {
    for (top_level_bodies) |script| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        // Tcl 9.1 for `lfilter`.
        try it.setTclVersion(.v9_1);
        it.compute_limit = 100_000_000;
        _ = it.eval(script) catch |e| {
            std.debug.print("script: {s}\n{s}\n", .{ script, it.str(it.result) catch "" });
            return e;
        };
        if (it.counter.mem_peak >= 32 << 20) {
            std.debug.print("script: {s}\npeak: {d}\n", .{ script, it.counter.mem_peak });
            return error.TestUnexpectedResult;
        }
    }
}

test "the collector keeps the values of the commands that run a body many times" {
    try gcSameAs(
        \\set r [lmap i {1 2 3 4 5 6} {string repeat $i 30}]
        \\set f [lfilter i {1 2 3 4 5 6} {expr {[string length [string repeat $i 30]] % 2 == 0 || $i > 3}}]
        \\set d {}
        \\foreach i {a b c d e} {dict set d $i [string repeat $i 20]}
        \\set m [dict map {k v} $d {string toupper $v}]
        \\set g [dict filter $d script {k v} {expr {$k ne "c" && [string length [string repeat $v 2]] > 0}}]
        \\set n {}
        \\dict for {k v} $d {append n $k[string length $v]}
        \\proc c {a b} {set s [string repeat x 40]; expr {[string length $a] - [string length $b]}}
        \\set o [lsort -command c [list [string repeat a 30] [string repeat b 10] [string repeat c 20] [string repeat d 5]]]
        \\set arms [list a {string repeat A 25} b {string repeat B 25}]
        \\set w [switch b $arms]
        \\set x [if {[string length [string repeat q 40]] > 0} {string repeat y 30}]
        \\set j 0
        \\while {$j < 5} {set t [string repeat z 40]; incr j}
        \\list $r $f $m $g $n $o $w $x [set k [string repeat k 10]] $j
    , 1, true);
}

test "a held value survives 100 collections and an unheld value is freed" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The values stay out of the frame of the test. The helpers keep the
    // addresses as integers with the low bit set, so a scan of a native
    // stack or of the saved registers does not see them as pointers.
    const kept = try holdNew(&it, "string repeat ab 30");
    const gone = try evalAddr(&it, "string repeat cd 30");
    // A third block of the same size keeps the page.
    _ = try holdNew(&it, "string repeat ef 30");
    _ = try it.eval("set zz 1");
    for (0..100) |_| collectClean(&it);
    try expectHeldText(&it, kept, "abababababababababababababababababababababababababababababab");
    try expectFreed(&it, gone & ~@as(usize, 1));
    releaseAt(&it, kept);
    collectClean(&it);
    try expectFreed(&it, kept & ~@as(usize, 1));
}

/// Evaluates `script` and gives the address of the string of its value
/// with the low bit set.
noinline fn evalAddr(it: *tcl.Interp, script: []const u8) !usize {
    return @intFromPtr((try it.eval(script)).str.ptr) | 1;
}

/// Evaluates `script`, holds its value, and gives the address of the
/// string with the low bit set.
noinline fn holdNew(it: *tcl.Interp, script: []const u8) !usize {
    const v = try it.eval(script);
    try it.hold(v);
    return @intFromPtr(v.str.ptr) | 1;
}

/// The held value with the string at the address `addr` (low bit set).
noinline fn heldAt(it: *tcl.Interp, addr: usize) ?tcl.Value {
    for (it.held.items) |h| if (h == .str and @intFromPtr(h.str.ptr) == addr & ~@as(usize, 1)) return h;
    return null;
}

noinline fn expectHeldText(it: *tcl.Interp, addr: usize, want: []const u8) !void {
    const v = heldAt(it, addr) orelse return error.TestValueNotHeld;
    try std.testing.expectEqualStrings(want, try it.str(v));
}

noinline fn releaseAt(it: *tcl.Interp, addr: usize) void {
    if (heldAt(it, addr)) |v| it.release(v);
}

/// Clears 64 KiB of the stack below the caller, then collects. The
/// frames of the helpers above left their values in that memory, and a
/// conservative scan of the stack reads it.
noinline fn collectClean(it: *tcl.Interp) void {
    clearStack();
    it.collect();
}

noinline fn clearStack() void {
    var buf: [65536]u8 = undefined;
    @memset(&buf, 0);
    std.mem.doNotOptimizeAway(&buf);
}

/// Fails when the collector kept the block at `addr`. It first prints
/// each word of the roots of `it` that points into the block, with the
/// field of `Interp` that holds the word.
fn expectFreed(it: *tcl.Interp, addr: usize) !void {
    const heap = @import("heap.zig");
    if (heap.isFree(it.heap, addr)) return;
    const words: [*]const usize = @ptrCast(@alignCast(it));
    for (0..@sizeOf(tcl.Interp) / @sizeOf(usize)) |w| {
        const v = words[w];
        if (v < addr or v >= addr + 64) continue;
        const off = w * @sizeOf(usize);
        inline for (@typeInfo(tcl.Interp).@"struct".field_names) |name| {
            const at = @offsetOf(tcl.Interp, name);
            if (off >= at and off < at + @sizeOf(@FieldType(tcl.Interp, name))) std.debug.print("root: Interp.{s} + {d} = 0x{x}\n", .{ name, off - at, v });
        }
    }
    for (it.held.items) |h| if (h == .str and @intFromPtr(h.str.ptr) == addr) std.debug.print("root: held\n", .{});
    return error.TestBlockNotFreed;
}

test "a range from addRoot keeps the values in it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    var slot: [2]tcl.Value = .{ try it.eval("string repeat xy 30"), try it.eval("string repeat zw 30") };
    try it.addRoot(std.mem.sliceAsBytes(&slot));
    _ = try it.eval("set zz 1");
    it.collect();
    try std.testing.expectEqualStrings("xyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxyxy", try it.str(slot[0]));
    try std.testing.expectEqualStrings("zwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzwzw", try it.str(slot[1]));
    it.removeRoot(std.mem.sliceAsBytes(&slot));
}

/// The steps left when the script reaches the memory limit.
fn stepsAtLimit(gc: bool, limit: usize) !u64 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.gc_on = gc;
    it.compute_limit = 1_000_000_000;
    it.mem_limit = limit;
    const r = it.eval("set l {}; for {set i 0} {$i < 100000000} {incr i} {lappend l [string repeat x 50]}");
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    return it.compute_limit;
}

test "with the collector off, the memory error stops at the same step" {
    const a = try stepsAtLimit(false, 8 << 20);
    const b = try stepsAtLimit(false, 8 << 20);
    try std.testing.expectEqual(a, b);
}

test "a loop under the limit gives the same result with the collector on or off" {
    for ([_]bool{ true, false }) |gc| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.gc_on = gc;
        it.compute_limit = 100_000_000;
        const v = try it.eval("set t 0; for {set i 0} {$i < 20000} {incr i} {set s [string repeat x [expr {$i % 50}]]; incr t [string length $s]}; set t");
        try std.testing.expectEqualStrings("490000", try it.str(v));
    }
}

// ---- lset in place ----

/// Runs `setup`, then the dropped form of `lset` on `name`, then `check`.
fn dropCheck(setup: []const u8, name: []const u8, index: []const u8, v: []const u8, script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval(setup);
    const cell = (try it.findVar(it.frame, name, false)).?;
    try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .str = index }, .{ .str = v }));
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
}

test "lset in place leaves a shared list alone" {
    try dropCheck("set a {1 2 3}; set b $a", "a", "0", "9", "list $a $b", "{9 2 3} {1 2 3}");
    // A result of the general command keeps its value.
    try check(&.{
        .{ "set a {1 2 3}; set b [lset a 0 9]; lset a 1 8; list $a $b", "{9 8 3} {9 2 3}" },
        .{ "set a {1 2 3}; set b $a; lset a 0 9; list $a $b", "{9 2 3} {1 2 3}" },
        .{ "set a {1 2 3}; lset a end 7; lset a end-1 6; lset a {0} 5", "5 6 7" },
        .{ "set a {a b}; lset a 2 c", "a b c" },
        .{ "set a {a b}; catch {lset a 3 c} m; set m", "list index out of range" },
    });
}

test "a second dropped lset writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval("set a [lrepeat 100 0]");
    const cell = (try it.findVar(it.frame, "a", false)).?;
    try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .int = 3 }, .{ .int = 5 }));
    const buf = cell.v.owned.list.obj.buf.ptr;
    const used = it.memUsed();
    for (0..1000) |i| try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .int = 4 }, .{ .int = @intCast(i) }));
    try std.testing.expectEqual(buf, cell.v.owned.list.obj.buf.ptr);
    try std.testing.expectEqual(used, it.memUsed());
    // A general read ends the ownership.
    try std.testing.expectEqualStrings("999", try it.str(try it.eval("lindex $a 4")));
    try std.testing.expect(cell.v == .val);
}

test "lset in a proc does not change the list of the caller" {
    try check(&.{
        .{ "proc f {l} {for {set i 0} {$i < 50} {incr i} {lset l 1 $i}; return $l}; set x {a b c}; list [f $x] $x", "{a 49 c} {a b c}" },
        .{ "proc g {} {upvar 1 v w; lset w 0 z}; set v {a b}; g; set v", "z b" },
        .{ "set v {a b c}; trace add variable v read {apply {{n i o} {set ::seen 1}}}; lset v 1 q; list $v $seen", "{a q c} 1" },
        .{ "set v {a b c}; set r {}; foreach e $v {lset v 0 X; lappend r $e}; list $r $v", "{a b c} {X b c}" },
    });
}

// ---- switch as bytecode ----

test "switch in a proc: the forms that compile" {
    try check(&.{
        .{ "proc t {op} {set s 0; switch -exact -- $op {INC {incr s} MOVE {incr s 2}}}; list [t INC] [t MOVE] [t X]", "1 2 {}" },
        .{ "proc t {x} {switch -- $x {a - b {return AB} c {return C} default {return D}}}; list [t a] [t b] [t c] [t q]", "AB AB C D" },
        .{ "proc t {x} {switch $x a {return A} b {return B}}; list [t a] [t b] [t c]", "A B {}" },
        .{ "proc t {x} {switch -exact -- $x {1 {return one} 2 {return two}}}; list [t 1] [t 2] [t 3] [t 02]", "one two {} {}" },
        .{ "proc t {x} {switch -- $x {{a b} {return sp} default {return no}}}; list [t {a b}] [t a]", "sp no" },
        .{ "proc t {x} {switch -- $x {default {return d} x {return x}}}; list [t default] [t x]", "d x" },
        .{ "proc t {x} {set r [switch -- $x {a {string cat 1 2} b - c {string cat 3}}]; return $r}; list [t a] [t b] [t c] [t d]", "12 3 3 {}" },
        .{ "proc t {x} {set r {}; foreach i {1 2 3} {switch -- $i {2 continue 3 break}; lappend r $i}; return $r}; t 0", "1" },
        .{ "proc t {i} {switch -- [incr i] {1 {return a} 2 {return b}}}; list [t 0] [t 1] [t 5]", "a b {}" },
    });
}

test "switch: the guard and the cases of the general path" {
    try check(&.{
        .{ "proc t {x} {switch -- $x {a {return A}}}; rename switch sw2; proc switch {args} {return hijack}; t a", "hijack" },
        .{ "namespace eval n {proc switch {args} {return ns}}; proc t {x} {switch -- $x {a {return A}}}; t a", "A" },
        .{ "proc t {x} {switch -- $x {a {error boom}}}; catch {t a} m; set m", "boom" },
        .{ "proc t {x} {switch -glob -- $x {a* {return glob}}}; t abc", "glob" },
        .{ "proc t {x} {switch $x {a {return A}}}; catch {t -x} m; set m", "" },
        .{ "catch {switch -x y {a {return A}}} m; set m", "bad option \"-x\": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --" },
        .{ "catch {switch -- x} m; set m", "extra switch pattern with no body" },
        .{ "catch {switch x {}} m; set m", "wrong # args: should be \"switch ?-option ...? string {?pattern body ...? ?default body?}\"" },
        .{ "proc t {x} {switch -- $x {a}}; catch {t a} m; set m", "extra switch pattern with no body" },
    });
}

test "messages of Tcl 8.6.16 from the suite" {
    try check(&.{
        .{ "set l {# 1 2 3}; lappend l", "# 1 2 3" },
        .{ "unset -nocomplain q; list [lappend q] [info exists q]", "{} 1" },
        .{ "set l \"1 \\{ 2\"; catch {lappend l} m; set m", "unmatched open brace in list" },
        .{ "catch {lmap {} {} {}} m; set m", "lmap varlist is empty" },
        .{ "catch {foreach {} {} {}} m; set m", "foreach varlist is empty" },
        .{ "catch {apply {x {} NO::SUCH} 1} m; set m", "namespace \"::NO::SUCH\" not found" },
        .{ "catch {dict incr d k 1 2} m; set m", "wrong # args: should be \"dict incr dictVarName key ?increment?\"" },
        .{ "catch {lsearch -index end+1 {a} a} m; set m", "index \"end+1\" cannot select an element from any list" },
        .{ "catch {lsort -index -1 {}} m; set m", "index \"-1\" cannot select an element from any list" },
        .{ "catch {lsearch -index end-5 {a} a} m; set m", "element -5 missing from sublist \"a\"" },
        .{ "catch {lsort -index 5 {{1 . c}}} m; set m", "element 5 missing from sublist \"1 . c\"" },
        .{ "catch {expr {0~0}} m; set m", "missing operator at _@_\nin expression \"0_@_~0\"" },
        .{ "catch {expr {()}} m; set m", "empty subexpression at _@_\nin expression \"(_@_)\"" },
        .{ "catch {expr {(}} m; set m", "unbalanced open paren\nin expression \"(\"" },
        .{ "catch {expr {a(0,)}} m; set m", "missing function argument at _@_\nin expression \"a(0,_@_)\"" },
        .{ "catch {expr {=}} m o; list $m [dict get $o -errorcode]", "{incomplete operator \"=\"\nin expression \"=\"} {TCL PARSE EXPR PARTOP}" },
        .{ "catch {expr {1 ? 2}} m; set m", "missing operator \":\" at _@_\nin expression \"1 ? 2_@_\"" },
        .{ "catch {expr {1 : 2}} m; set m", "unexpected operator \":\" without preceding \"?\"\nin expression \"1 : 2\"" },
        .{ "dict info {a 1 b 2}", "2 entries in table" },
        .{ "list [catch {dict info} m] $m [catch {dict info x} m] $m", "1 {wrong # args: should be \"dict info dictionary\"} 1 {missing value to go with key}" },
        .{ "set ::gx 0; list [info globals gx] [info globals :gx] [info globals ::gx] [info globals ::::gx]", "gx {} gx gx" },
        .{ "namespace eval nc {variable V 1}; set g 1; list [info vars *V*] [info globals *V*] [info vars nc::*] [info vars ::nc::V]", "{} {} ::nc::V ::nc::V" },
        .{ "namespace eval nc {variable V 1}; set g 1; namespace eval nc {lsort [info vars {[gV]}]}", "V g" },
        .{ "set x 08; list [catch {expr {$x + 1}} m] $m", "1 {can't use invalid octal number as operand of \"+\"}" },
        .{ "set x 08.5; expr {$x + 1}", "9.5" },
        .{ "set x 08e1; expr {$x + 1}", "81.0" },
        .{ "catch {expr {08}} m o; list $m [dict get $o -errorcode]", "{invalid bareword \"08\"\nin expression \"08\";\nshould be \"$08\" or \"{08}\" or \"08(...)\" or ... (invalid octal number?)} {TCL PARSE EXPR BADNUMBER OCTAL}" },
        .{ "set e \"123456789012345678901234567890*\\{abcdefghijklmnopqrstuvwxyz\"; catch {expr $e} m; set m", "missing close-brace\nin expression \"...012345678901234567890*{abcdefghijklmnopqrstuv...\"" },
        .{ "catch {expr {sin(1,2)}} m o; string match {*parsing*} [dict get $o -errorinfo]", "0" },
        .{ "catch {expr {1 +}} m o; dict get $o -errorinfo", "missing operand at _@_\nin expression \"1 +_@_\"\n    (parsing expression \"1 +\")\n    invoked from within\n\"expr {1 +}\"" },
    });
}

// ---- lassign and lset as bytecode ----

test "lassign in a proc" {
    try check(&.{
        .{ "proc t {} {lassign {1 2 3 4} x y; list $x $y}; t", "1 2" },
        .{ "proc t {} {set r [lassign {1 2 3 4} x y]; list $x $y $r}; t", "1 2 {3 4}" },
        .{ "proc t {} {set r [lassign {1} x y z]; list $x $y $z $r}; t", "1 {} {} {}" },
        .{ "proc t {} {lassign {a b} v(1) w; list [array get v] $w}; t", "{1 a} b" },
        .{ "proc t {} {upvar 1 g l; lassign {p q} l m; list $l $m}; set g 0; t; set g", "p" },
        .{ "proc t {} {trace add variable x write {apply {{a b c} {set ::hit 1}}}; lassign {5 6} x y; list $x $y $::hit}; t", "5 6 1" },
        .{ "proc t {} {lassign {a {b c} d} x y; list $y}; t", "{b c}" },
        .{ "proc t {} {catch {lassign {a {b} c} x y z} m; set m}; set hit {}; t", "" },
        .{ "set s \"a \\{b\"; proc t {s} {catch {lassign $s x} m; set m}; t $s", "unmatched open brace in list" },
        .{ "proc t {} {lassign {1 2} x y}; rename lassign la2; proc lassign {args} {return hijack}; t", "hijack" },
    });
}

test "lassign, foreach, and lmap keep their names when the list word compiles a loop of its own" {
    // The list word of each command compiles after the table of names of
    // the command, and a nested lmap, foreach, or lassign adds its own
    // table (ztcl#1230).
    try check(&.{
        .{ "foreach line {{a b} {c d}} { lassign [lmap v $line { string map {x y} $v }] p q; lappend o [list $p $q] }; set o", "{a b} {c d}" },
        .{ "proc t {} {foreach line {{a b} {c d}} { lassign [lmap v $line { string map {x y} $v }] p q; lappend o [list $p $q] }; set o}; t", "{a b} {c d}" },
        .{ "proc t {} {set r [lassign [lmap v {1 2 3} {set v}] p]; list $p $r}; t", "1 {2 3}" },
        .{ "proc t {} {lassign [lassign {1 2 3} a] b c; list $a $b $c}; t", "1 2 3" },
        .{ "proc t {} {foreach x [lmap v {a b} {set v}] { lappend o $x }; set o}; t", "a b" },
        .{ "proc t {} {set o {}; foreach x [lassign {1 2 3} p] { lappend o $x }; list $o $p}; t", "{2 3} 1" },
        .{ "proc t {} {foreach {a b} [lmap v {1 2 3 4} {set v}] { lappend o $a-$b }; set o}; t", "1-2 3-4" },
        .{ "proc t {} {lmap x [lmap v {a b} {string toupper $v}] {set x}}; t", "A B" },
        .{ "proc t {} {foreach x [foreach v {1 2} {}] y [lmap w {a b} {set w}] { lappend o $x/$y }; set o}; t", "/a /b" },
    });
}

test "lset in a proc" {
    try check(&.{
        .{ "proc t {} {set l {a b c}; lset l 1 Z; lset l end Q; lset l 0 {x y}; set l}; t", "{x y} Z Q" },
        .{ "proc t {} {set l {a b c}; catch {lset l 5 Z} m; list $l $m}; t", "{a b c} {list index out of range}" },
        .{ "proc t {} {set l {a b c}; set m [lset l 0 Z]; lset l 1 Y; list $l $m}; t", "{Z Y c} {Z b c}" },
        .{ "proc t {} {set l {a b c}; set k $l; lset l 0 Z; lset l 1 Y; list $l $k}; t", "{Z Y c} {a b c}" },
        .{ "set gl {o p}; proc t {} {global gl; lset gl 0 NEW; set gl}; t", "NEW p" },
        .{ "proc t {} {lset nope 0 x}; catch {t} m; set m", "can't read \"nope\": no such variable" },
        .{ "proc t {} {set l {a b c}; foreach e $l {lset l 0 X}; set l}; t", "X b c" },
        .{ "proc t {} {set l {a b c}; set r {}; foreach e $l {lset l 0 X; lappend r $e}; list $r $l}; t", "{a b c} {X b c}" },
        .{ "proc t {} {set l {a b}; lset l 0 1; lappend l c; lset l 1 2; set l}; t", "1 2 c" },
        .{ "proc t {} {set l {1 2 3 4}; lset l 0 9; dict set l 5 6; dict incr l 9; set l}; t", "9 3 3 4 5 6" },
        .{ "proc t {} {set l {a b}; lset l 0 1}; rename lset ls2; proc lset {args} {return hijack}; t", "hijack" },
    });
}

test "binary format writes at a cursor that X and @ move back" {
    // As Tcl (binary-2.8, 16.*, 17.3): a field after X or @ writes over
    // the bytes there and keeps the bytes after it.
    try check(&.{
        .{ "binary encode hex [binary format a*X3a2 foobar x]", "666f6f780072" },
        .{ "binary format A*X3A2 foobar x", "foox r" },
        .{ "binary format a*X*a foo z", "zoo" },
        .{ "binary format a*X3a foobar z", "foozar" },
        .{ "binary format {a*  @0  a2 @* a*} foobar ab blat", "abobarblat" },
        .{ "binary encode hex [binary format a3@5a1 abc d]", "6162630000" ++ "64" },
    });
}

// ---- base64 ----

test "binary encode and decode base64" {
    try check(&.{
        .{ "binary encode base64 {}", "" },
        .{ "binary encode base64 a", "YQ==" },
        .{ "binary encode base64 ab", "YWI=" },
        .{ "binary encode base64 abc", "YWJj" },
        .{ "binary encode base64 abcd", "YWJjZA==" },
        .{ "binary decode base64 YQ==", "a" },
        .{ "binary decode base64 YWI=", "ab" },
        .{ "binary decode base64 YWJj", "abc" },
        .{ "binary decode base64 \"YWJj\\nZA==\"", "abcd" },
        // Tcl skips more padding with no -strict.
        .{ "binary decode base64 YWJj====", "abc" },
        .{ "binary decode base64 -strict \"YWJj ZA==\"", "!invalid base64 character \" \" at position 4" },
        .{ "binary decode base64 YQ==Y", "a" },
        .{ "binary decode base64 \"Y!Q=\"", "a" },
        .{ "binary encode base64 -maxlen 4 -wrapchar | abcdefgh", "YWJj|ZGVm|Z2g=" },
        .{ "string length [binary decode base64 [binary encode base64 [string repeat ab 1000]]]", "2000" },
        .{ "binary encode base64 \"\\u00e9\\u00ff\"", "6f8=" },
        .{ "string length [binary decode base64 6f8=]", "2" },
        .{ "binary encode hex abc", "616263" },
    });
}

test "a forged tail code runs no tail call" {
    try check(&.{
        .{ "proc p {} {return -code 2147483632}; catch p", "2147483632" },
        .{ "proc q {} {catch {tailcall string repeat Z 3} m; return -code 2147483632}; list [catch q r] $r", "2147483632 {}" },
    });
}

test "a constructor keeps its call chain through collections" {
    // The same script with and without a collection at each allocation.
    // `self caller` and `next` read the call chain of the outer `new`.
    const script =
        \\oo::class create Foo {
        \\    constructor {} { for {set i 0} {$i < 100} {incr i} { set x [string repeat ab 50] }; set ::c [catch {self caller} ::cr] }
        \\    method m {} { for {set i 0} {$i < 100} {incr i} { set x [string repeat cd 50] }; return [self next] }
        \\}
        \\oo::class create Bar { superclass Foo; method m {} { for {set i 0} {$i < 50} {incr i} { set y [string repeat ef 50] }; next } }
        \\set o [Bar new]
        \\list $::c $::cr [$o m]
    ;
    var got: [2][]const u8 = undefined;
    for ([_]u32{ 0, 1 }, 0..) |stress, k| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.setGcStress(stress);
        got[k] = try std.testing.allocator.dupe(u8, try it.str(try it.eval(script)));
    }
    defer for (got) |g| std.testing.allocator.free(g);
    try std.testing.expectEqualStrings(got[0], got[1]);
}

comptime {
    _ = @import("thread_tests.zig");
    _ = @import("launch_tests.zig");
    _ = @import("vm_tests.zig");
    _ = @import("isolate_tests.zig");
    _ = @import("gc_tests.zig");
    _ = @import("testkit.zig");
    _ = @import("observe_tests.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("localsock_windows.zig");
    _ = @import("tui/cmd_tests.zig");
}

test "a long source collects, also with the precise roots" {
    // The file makes 200 MB of garbage under a limit of 16 MB. A precise
    // build collects only in a clean chain of frames, and `source` keeps
    // its script in that chain, so the run ends with no memory error.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".");
    _ = try it.eval(try testkit.own(it.alloc(),
        \\file mkdir .zig-cache/ztcl-source-gc
        \\set f [open .zig-cache/ztcl-source-gc/churn.tcl w]
        \\puts $f {for {set i 0} {$i < 2000} {incr i} { set s [string repeat x 100000] }; set done 1}
        \\close $f
    ));
    it.mem_limit = it.memUsed() + (16 << 20);
    _ = try it.eval(try testkit.own(it.alloc(), "source .zig-cache/ztcl-source-gc/churn.tcl"));
    try std.testing.expectEqual(@as(?i64, 1), (try it.eval("set done")).asInt());
    it.mem_limit = std.math.maxInt(usize);
    _ = try it.eval(try testkit.own(it.alloc(), "file delete -force .zig-cache/ztcl-source-gc"));
}

test "format: the fast %f gives the digits of the exact path" {
    const fmt_mod = @import("format.zig");
    var rng = std.Random.DefaultPrng.init(0x5eed);
    const r = rng.random();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [72]u8 = undefined;
    var fast: usize = 0;
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const prec = r.uintLessThan(usize, 10);
        // Values of each scale, and values on a grid of halves, where
        // the ties are.
        const x: f64 = switch (r.uintLessThan(u8, 4)) {
            0 => r.float(f64) * 100,
            1 => r.float(f64) * 1e12,
            2 => @as(f64, @floatFromInt(r.uintLessThan(u64, 1_000_000))) / std.math.pow(f64, 10, @floatFromInt(prec + 1)),
            else => @as(f64, @floatFromInt(r.uintLessThan(u64, 1_000_000))) / 8.0,
        };
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const slow = try fmt_mod.formatFloat(a, x, 'f', prec, false);
        if (fmt_mod.fastFixed(&buf, x, prec)) |got| {
            fast += 1;
            std.testing.expectEqualStrings(slow, got) catch |e| {
                std.debug.print("x={e} prec={d}\n", .{ x, prec });
                return e;
            };
        }
    }
    // Most values take the fast path.
    try std.testing.expect(fast > 150_000);
}

test "exec -encoding: the output in an encoding in Tcl 9.1, a bad option in Tcl 8.6" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 4", try it.str(try it.eval("set r [exec -encoding iso8859-1 /bin/sh -c {printf 'caf\\351'}]; list [expr {$r eq \"caf\\u00e9\"}] [string length $r]")));
    try std.testing.expectEqualStrings("1 {unknown encoding \"nosuch\"} {No value given for option -encoding}", try it.str(try it.eval("list [catch {exec -encoding nosuch /bin/true} m] $m [lindex [list [catch {exec -encoding} m2] $m2] 1]")));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("exec -encoding utf-8 /bin/true"));
    try std.testing.expectEqualStrings("bad option \"-encoding\": must be -ignorestderr, -keepnewline, or --", try it.str(it.result));
}

test "exec -vm needs the vm capability, and open |-vm too" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    try std.testing.expectError(error.TclError, it.eval("exec -vm vm1 /bin/true"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("open {|-vm vm1 /bin/true}"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -vm"));
    try std.testing.expectError(error.TclError, it.eval("exec -isolation vm /bin/true"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -memory 64 /bin/true"));
    try std.testing.expectEqualStrings("option \"-memory\" needs -isolation vm", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -isolation cloud /bin/true"));
    try std.testing.expectEqualStrings("bad isolation \"cloud\": must be none or vm", try it.str(it.result));
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("exec -isolation none /bin/echo x")));
    try std.testing.expectError(error.TclError, it.eval("exec -bogus true"));
    try std.testing.expectEqualStrings("bad option \"-bogus\": must be -ignorestderr, -keepnewline, or --", try it.str(it.result));
}

test "file in host mode on Windows: the separator, the native names, the drives, and the file system of the host" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("absolute volumerelative", try it.str(try it.eval("list [file pathtype C:/a] [file pathtype /a]")));
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [expr {[file separator] eq \"\\\\\"}] [expr {[file nativename C:/a/b] eq \"C:\\\\a\\\\b\"}]")));
    // The drive of the current folder is one of the drives, and it has a
    // file system with a name.
    const drive = try it.str(try it.eval("string range [pwd] 0 2"));
    const vols = try it.str(try it.eval("file volumes"));
    try std.testing.expect(std.mem.indexOf(u8, vols, drive) != null);
    const sys = try it.str(try it.eval("file system [pwd]"));
    try std.testing.expect(std.mem.startsWith(u8, sys, "native ") and !std.mem.eql(u8, sys, "native root"));
    // In the root folder the answers stay the ones of the root.
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings("/ / a/b {native root}", try it.str(try it.eval("list [file separator] [file volumes] [file nativename a/b] [file system a]")));
}

test "file extension and file rootname of names with dots, as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings(".hidden .hidden .b . . . {} .x", try it.str(try it.eval("lmap p {.hidden a/.hidden .a.b .. . foo. a.b/c /.x} {file extension $p}")));
    try std.testing.expectEqualStrings("{} a/ .a . {} foo a.b/c /", try it.str(try it.eval("lmap p {.hidden a/.hidden .a.b .. . foo. a.b/c /.x} {file rootname $p}")));
}

test "file copy and file rename to a file that exists give the message of tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval("file delete -force cp; file mkdir cp/d/n.txt; close [open cp/n.txt w]; file copy cp/n.txt cp/m.txt");
    defer _ = it.eval("file delete -force cp") catch {};
    const cases = [_][2][]const u8{
        .{ "file copy cp/n.txt cp/m.txt", "error copying \"cp/n.txt\" to \"cp/m.txt\": file already exists" },
        .{ "file rename cp/n.txt cp/m.txt", "error renaming \"cp/n.txt\" to \"cp/m.txt\": file already exists" },
        .{ "file copy cp/n.txt cp/d", "error copying \"cp/n.txt\" to \"cp/d/n.txt\": file already exists" },
        .{ "file copy cp/n.txt cp/d/", "error copying \"cp/n.txt\" to \"cp/d/n.txt\": file already exists" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings("POSIX EEXIST {file already exists}", try it.str(it.error_code));
    }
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

test "file separator, system, volumes, and tempfile check the count of their arguments" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    const cases = [_][2][]const u8{
        .{ "file separator a b", "wrong # args: should be \"file separator ?name?\"" },
        .{ "file system a b c d", "wrong # args: should be \"file system name\"" },
        .{ "file volumes a", "wrong # args: should be \"file volumes\"" },
        .{ "file tempfile a b c", "wrong # args: should be \"file tempfile ?nameVar? ?template?\"" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings("TCL WRONGARGS", try it.str(it.error_code));
    }
    try std.testing.expectEqualStrings("/ /", try it.str(try it.eval("list [file separator] [file separator a]")));
}

test "file stat with no variable: an error in Tcl 8.6, a dictionary in Tcl 9.1" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "{wrong # args: should be \"file stat name varName\"} {TCL WRONGARGS}", "{could not read \"nope.txt\": no such file or directory} {POSIX ENOENT {no such file or directory}}" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setRoot(&it, ".");
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("catch {file stat nope.txt} m o; list $m [dict get $o -errorcode]")));
    }
}

test "chan configure -stat: the data of an open file in Tcl 9.1, an unknown option in Tcl 8.6" {
    const script =
        \\set f [open ztcl-chan-stat.txt w]
        \\fconfigure $f -buffering none
        \\puts -nonewline $f abc
        \\set r [list [catch {fconfigure $f -stat} d]]
        \\if {![lindex $r 0]} {lappend r [dict keys $d] [dict get $d size] [dict get $d type] [dict get [chan configure $f -st] size] [lsearch [fconfigure $f] -stat]}
        \\lappend r [catch {fconfigure $f -nope} m] $m [catch {fconfigure $f -stat 1} m] $m
        \\close $f
        \\file delete ztcl-chan-stat.txt
        \\set r
    ;
    const tail = " 1 {bad option \"-stat\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation}";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 1 {bad option \"-nope\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation} 1 {bad option \"-stat\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation}",
        "0 {dev ino nlink uid gid size atime mtime ctime mode type} 3 file 3 -1 1 {bad option \"-nope\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat}" ++ tail,
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setRoot(&it, ".");
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "trace variable, vdelete, and vinfo: present in Tcl 8.6, absent in Tcl 9.1 (TIP 673)" {
    const bad = "1 {bad option \"variable\": must be add, info, or remove} 1 {bad option \"vdelete\": must be add, info, or remove} 1 {bad option \"v\": must be add, info, or remove} 0";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "0 {} 0 {} 1 {bad option \"v\": must be add, info, remove, variable, vdelete, or vinfo} 0", bad }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("proc t args {}; list [catch {trace variable x w t} m] $m [catch {trace vdelete x w t} m] $m [catch {trace v x} m] $m [catch {trace add variable x write t; trace info variable x; trace remove variable x write t}]")));
    }
}

test "binary takes a unique prefix of a subcommand" {
    // As Tcl (binary-1.3, 19.1).
    try check(&.{
        .{ "binary f", "!wrong # args: should be \"binary format formatString ?arg ...?\"" },
        .{ "binary s", "!wrong # args: should be \"binary scan value formatString ?varName ...?\"" },
        .{ "binary e hex ab", "6162" },
        .{ "binary fo a2 x", "x\x00" },
        .{ "binary x", "!unknown or ambiguous subcommand \"x\": must be decode, encode, format, or scan" },
        .{ "binary {}", "!unknown or ambiguous subcommand \"\": must be decode, encode, format, or scan" },
    });
}

test "binary scan has the field C in Tcl 9.1 only (TIP 586)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {list [binary scan "abc def \x00  " C* v] $v}
        \\    {list [binary scan "abc\x00ghiXY" C7a2 v w] $v $w}
        \\    {list [binary scan "abc" C v] $v}
        \\    {list [binary scan "\x00bc" C3 v] $v}
        \\    {list [binary scan "ab" C3 v]}
        \\    {binary format C abc}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const bad = "bad field specifier \"C\"";
    const old = bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad;
    const new = "1 {abc def }|2 abc XY|1 a|1 {}|0|" ++ bad;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ old, new }) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "format and scan keep 32 bits with no size in Tcl 9.1 only (TIP 697)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {format {%x %d %u %o} -1 7810179016327718216 -1 -1}
        \\    {format {%lx %ld %llx %Ld %hx} -1 7810179016327718216 -1 100000000000000000000 -1}
        \\    {format {%08x %#x %5d} 0xaaaaaaaaab -1 4294967297}
        \\    {format {%zd %td %jd %qd} 8589934592 8589934592 8589934592 8589934592}
        \\    {scan {ffffffffffffffff 4294967280 4294967280 -1} {%x %d %u %u}}
        \\    {scan {20000000000000000000 20000000000000000000 20000000000000000000 20000000000000000000} {%d %ld %lld %Ld}}
        \\    {scan {-5 -5000000000 8589934592 12} {%d %d %ld %hd}}
        \\    {scan {42 43 44 8589934592} {%jd %qd %zd %td}}
        \\    {scan 207698809136909011942886895 %llu}
        \\    {scan -207698809136909011942886895 %llu}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const want = [_][]const u8{
        "ffffffffffffffff 7810179016327718216 18446744073709551615 1777777777777777777777|bad field specifier \"L\"|aaaaaaaaab 0xffffffffffffffff 4294967297|bad field specifier \"z\"|-1 4294967280 4294967280 18446744073709551615|9223372036854775807 9223372036854775807 20000000000000000000 9223372036854775807|-5 -5000000000 8589934592 12|bad scan conversion character \"j\"|unsigned bignum scans are invalid|unsigned bignum scans are invalid",
        "ffffffff 1819043144 4294967295 37777777777|ffffffffffffffff 7810179016327718216 -1 100000000000000000000 ffff|aaaaaaab 0xffffffff     1|8589934592 8589934592 8589934592 8589934592|2147483647 -16 4294967280 4294967295|2147483647 9223372036854775807 20000000000000000000 20000000000000000000|-5 -2147483648 8589934592 12|42 43 44 8589934592|207698809136909011942886895|unsigned bignum scans are invalid",
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, want) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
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

test "format: an integer above 64 bits in base 8, and the prefix of the alternate form" {
    const script = "list [format %llo 18446744073709551616] [format %llo 123456789012345678901234567890] [format %#llx -18446744073709551617] [format %#llo -5] [format %#o 8] [format %#X 255] [format %#x 0] [catch {format %Ld 5}]";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "2000000000000000000000 143564417755415637016711617605322 -0x10000000000000001 -05 010 0XFF 0x0 1",
        "2000000000000000000000 143564417755415637016711617605322 -0x10000000000000001 -0o5 0o10 0xFF 0 0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "a script file with CR LF line ends: a backslash at the end of a line joins the lines" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("2 3", try it.str(try it.evalFile("set x [list a \\\r\n b]\r\nset y \"p\rq\"\r\nlist [llength $x] [string length $y]\r\n")));
    try std.testing.expectEqualStrings("a\nb", try tcl.Interp.scriptLines(std.testing.allocator, "a\nb"));
}

test "ztcl::probe add -line refuses a line above 32 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("proc p {} {}; list [catch {ztcl::probe add -proc p -line 9223372036854775807}] [catch {ztcl::probe add -proc p -line 4294967297}]")));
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

test "a file writes the line end of the platform, and binary reads back as lf" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".");
    _ = try it.eval(try testkit.own(it.alloc(), "file mkdir .zig-cache/ztcl-crlf-test"));
    const r = try it.str(try it.eval(try testkit.own(it.alloc(),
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
    _ = try it.eval(try testkit.own(it.alloc(), "file delete -force .zig-cache/ztcl-crlf-test"));
}

test "dict incr in a loop body at the top level writes the dict in place (#622)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set words {}; for {set i 0} {$i < 4000} {incr i} { lappend words w[expr {$i % 2000}] }");
    const before = it.heap.allocatedBytes();
    // A copy of the dict at each call allocates about 2,000 pairs
    // each time: more than 200 MB for the loops.
    _ = try it.eval("set c {}; foreach w $words { dict incr c $w }; set i 0; while {$i < 4000} { dict set c [lindex $words $i] x; incr i }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    try std.testing.expectEqualStrings("2000 x 2", try it.str(try it.eval("list [dict size $c] [dict get $c w5] [set r [foreach w {a a} { dict incr c $w }]; dict get $c a]")));
}

test "dict get on a shared list reads its pairs one time (#1448)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set pairs {}; for {set i 0} {$i < 2000} {incr i} { lappend pairs $i [list a $i] }; set shared [list x $pairs]; set d [lindex $shared 1]");
    const before = it.heap.allocatedBytes();
    // New pairs at each call allocate about 2,000 pairs each time: more
    // than 100 MB for the loop.
    _ = try it.eval("for {set i 0} {$i < 2000} {incr i} { dict get $d $i }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    // The list stays the same value for each holder, and a write after
    // the reads changes only the copy that it writes.
    try std.testing.expectEqualStrings("{a 7} 4000 {a 1999} 1 {a 7}", try it.str(try it.eval("list [dict get [lindex $shared 1] 7] [llength $d] [lindex $d end] [string equal $d $pairs] [dict get $pairs 7]")));
    try std.testing.expectEqualStrings("{a 7} b 4002 4000 z", try it.str(try it.eval("set e $d; lappend e 7 b; lset d 1 z; list [dict get $pairs 7] [dict get $e 7] [llength $e] [llength $d] [dict get $d 0]")));
    // A list with a key that comes twice keeps both pairs as a list, and
    // a lookup gives the last value.
    try std.testing.expectEqualStrings("2 4 {k 1 k 2}", try it.str(try it.eval("set l [list k 1 k 2]; set h [list $l]; list [dict get $l k] [llength $l] [lindex $h 0]")));
}

test "dict update, dict with, and dict unset write an owned dict in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set d {}; for {set i 0} {$i < 2000} {incr i} { dict set d k$i [list a $i] }");
    const before = it.heap.allocatedBytes();
    // A copy of the dict at each call allocates about 2,000 pairs each
    // time: more than 100 MB for the loops.
    _ = try it.eval(
        \\for {set i 0} {$i < 2000} {incr i} { dict update d k$i v { lset v 1 [expr {$i + 1}] } }
        \\for {set i 0} {$i < 2000} {incr i} { dict update d n$i v { set v $i } }
        \\for {set i 0} {$i < 2000} {incr i} { dict with d k$i { incr a } }
        \\for {set i 0} {$i < 2000} {incr i} { dict unset d n$i }
    );
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    try std.testing.expectEqualStrings("2000 {a 1001} {a 2}", try it.str(try it.eval("list [dict size $d] [dict get $d k999] [dict get $d k0]")));
    // A copy of the dict in another variable stays the same value.
    try std.testing.expectEqualStrings("{a 1001} {a 1002} 2000 1999 {a 9}", try it.str(try it.eval(
        \\set e $d; dict update d k999 v { lset v 1 1002 }; set r [list [dict get $e k999] [dict get $d k999]]
        \\set e $d; dict unset d k5; lappend r [dict size $e] [dict size $d]
        \\set e $d; dict with d k6 { incr a }; lappend r [dict get $d k6]
    )));
    // A variable with the name of a key of its own dict: the result of
    // tclsh 8.6.16 (dict.test, dict-22.11).
    try std.testing.expectEqualStrings("t {inner 2 t {inner 2 t {inner 2}}}", try it.str(try it.eval(
        \\set foo {t {t {t {inner 1}}}}
        \\for {set i 0} {$i < 2} {incr i} { dict set foo n$i 0 }
        \\dict unset foo n0; dict unset foo n1
        \\dict with foo { dict with t { dict with t { dict with t { incr inner } } } }
        \\set foo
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
        try std.testing.expectEqual(c.line, it.proc_line);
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
        try std.testing.expectEqual(c.file_line, it.file_line);
        try std.testing.expectEqual(c.line, it.proc_line);
        try std.testing.expectEqualStrings(c.trace, try it.str(it.last_info));
        // `eval` runs the same text as one script. Tcl compiles its `for`,
        // `while`, and `if`, so the trace has no line of them.
        var plain: tcl.Interp = undefined;
        try plain.init(std.testing.allocator);
        defer plain.deinit();
        try std.testing.expectError(error.TclError, plain.eval(c.script));
        try std.testing.expectEqual(@as(u32, 0), plain.file_line);
        if (c.file_line != 0 and std.mem.indexOf(u8, c.script, "foreach") == null) try std.testing.expect(std.mem.indexOf(u8, try plain.str(plain.last_info), "invoked from within") == null);
    }
}

test "file home, file tildeexpand, and file tempdir of Tcl 9.1 in the root folder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try std.testing.expectEqualStrings("/ /a/b a/~", try it.str(try it.eval("list [file home] [file tildeexpand ~/a/b] [file tildeexpand a/~]")));
    try std.testing.expectError(error.TclError, it.eval("file home nosuchuserx"));
    try std.testing.expectEqualStrings("user \"nosuchuserx\" doesn't exist", try it.str(it.result));
    try std.testing.expectEqualStrings("TCL VALUE PATH NOUSER", try it.str(it.error_code));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("set d [file tempdir]; set r [list [file isdirectory $d] [string match /tmp/tcl_?????? $d] [string match /tmp/x_?????? [set e [file tempdir x]]]]; file delete $d $e; set r")));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("file home"));
    try std.testing.expect(std.mem.startsWith(u8, try it.str(it.result), "unknown or ambiguous subcommand \"home\""));
}

test "Tcl 8.6: a name in namespace eval skips a global that unset removed, and finds a declared one" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    // ztcl#1237: the global entry of an unset variable stays, and set in
    // namespace eval wrote it.
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("set v 1; unset v; namespace eval ::n {set v 2}; list [info exists ::v] [info exists ::n::v]")));
    try std.testing.expectEqualStrings("{} {}", try it.str(try it.eval("set w 1; unset w; list [namespace which -variable w] [namespace eval ::n {namespace which -variable w}]")));
    // A global that variable declared with no value exists in Tcl 8.6.
    try std.testing.expectEqualStrings("1 0 ::m::d", try it.str(try it.eval("variable g; namespace eval ::k {set g 5}; namespace eval ::m {variable d}; list [info exists ::g] [info exists ::k::g] [namespace which -variable ::m::d]")));
    // A namespace variable that unset removed: the read finds the global.
    try std.testing.expectEqualStrings("G 0", try it.str(try it.eval("namespace eval ::p {set x 1; unset x}; set ::x G; list [namespace eval ::p {set x}] [info exists ::p::x]")));
    // In a proc, with the compiled form.
    try std.testing.expectEqualStrings("0 1 0 1", try it.str(try it.eval("proc q {} {set ::y 1; unset ::y; namespace eval ::r {set y 2}; list [info exists ::y] [info exists ::r::y]}; concat [q] [q]")));
    // A link in the namespace wins over the global, even when its target
    // has no value: the variable of an object (oo-20.14), upvar 0, and
    // namespace upvar.
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("oo::object create lo; oo::objdefine lo export variable; namespace eval ::l1 {lo variable x; set x ok}; set x bad; namespace eval ::l2 {lo variable x; set x}")));
    try std.testing.expectEqualStrings("gy in3", try it.str(try it.eval("set y gy; namespace eval ::l3 {upvar 0 ::l3::q y; set y in3}; list $y [set ::l3::q]")));
    try std.testing.expectEqualStrings("gz in4", try it.str(try it.eval("set z gz; namespace eval ::l5 {}; namespace eval ::l4 {namespace upvar ::l5 w z; set z in4}; list $z [set ::l5::w]")));
    try std.testing.expectEqualStrings("0 ::l7::u", try it.str(try it.eval("set u gu; namespace eval ::l7 {upvar #0 ::l7::t u}; namespace eval ::l7 {list [info exists u] [namespace which -variable u]}")));
}

test "file type and file lstat of a symbolic link in host mode give the link, as in tclsh" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-lstat-test]; file delete -force $d; file mkdir $d; close [open $d/n.txt w]"));
    defer _ = it.eval("file delete -force $d") catch {};
    const lnk = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}/lnk", .{try it.str(try it.eval("set d"))}, 0);
    defer std.testing.allocator.free(lnk);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("n.txt", linux.AT.FDCWD, lnk)));
    try std.testing.expectEqualStrings("link file link file", try it.str(try it.eval("file lstat $d/lnk l; file stat $d/lnk s; list [file type $d/lnk] [file type $d/n.txt] $l(type) $s(type)")));
}

test "host mode follows a symbolic link to a folder in stat and mkdir, and the root folder does not" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-follow-test]; file delete -force $d; file mkdir $d/real; cd $d; file link -symbolic lnk real; close [open real/nope-yet w]; file link -symbolic gone real/nope-yet; file delete real/nope-yet"));
    // The test moves its root into the folder, so the delete runs in a
    // host interpreter of its own.
    defer testkit.removeOwn("ztcl-follow-test");
    const top = try std.testing.allocator.dupe(u8, try it.str(try it.eval("file dirname [file dirname $d]")));
    defer std.testing.allocator.free(top);
    // As tclsh: stat follows the link, and lstat and `file type` do not.
    try std.testing.expectEqualStrings("1 link directory link", try it.str(try it.eval("file stat lnk s; file lstat lnk l; list [file isdirectory lnk] [file type lnk] $s(type) $l(type)")));
    // A link with no target does not exist for stat.
    try std.testing.expectEqualStrings("0 link", try it.str(try it.eval("list [file exists gone] [file type gone]")));
    // `file mkdir` goes through the link. macOS has /tmp as such a link.
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("file mkdir lnk/a/b; file mkdir lnk; list [file isdirectory real/a/b] [file isdirectory lnk/a]")));
    // `file delete -force` removes a link and keeps its target: the
    // folder `out` and its file stay.
    try std.testing.expectEqualStrings("0 1 0", try it.str(try it.eval("file mkdir out tree; close [open out/keep.txt w]; file link -symbolic tree/to-out [file join $d out]; file link -symbolic tree/dangling [file join $d out keep.txt]; file delete -force tree; set r [list [file exists tree] [file exists out/keep.txt]]; file link -symbolic one out; file delete one; lappend r [file exists one]")));
    // The root folder follows no link.
    _ = try it.eval("cd $d/../..");
    try std.testing.expectEqualStrings(top, try it.str(try it.eval("pwd")));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-follow-test"));
    try std.testing.expectEqualStrings("0 link", try it.str(try it.eval("file lstat lnk l; list [file isdirectory lnk] $l(type)")));
}

test "file normalize in host mode resolves each link but the last name, as tclsh" {
    if (!tcl.fileattr.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-normalize-test]; file delete -force $d; file mkdir $d/real/sub $d/real/d2"));
    defer testkit.removeOwn("ztcl-normalize-test");
    const d = try it.str(try it.eval("set d"));
    const linux = tcl.sys.os;
    for ([_][2][]const u8{ .{ "link", "real" }, .{ "link2", "link" }, .{ "sublink", "real/sub" }, .{ "loopa", "loopb" }, .{ "loopb", "loopa" }, .{ "real/up", "../real" } }) |l| {
        const name = try std.fmt.allocPrintSentinel(it.alloc(), "{s}/{s}", .{ d, l[0] }, 0);
        const target = try it.alloc().dupeSentinel(u8, l[1], 0);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(target, linux.AT.FDCWD, name)));
    }
    // The lines of tclsh 8.6.16 for the same tree (ztcl#1322).
    try std.testing.expectEqualStrings(
        "real/sub link real/sub link2 real real real/d2 real/missing/x real/sub/missing loopa/x loopa real/sub real/up real/sub real/sub sublink real/sub/x",
        try it.str(try it.eval(
            \\set out {}
            \\foreach p {link/sub link link2/sub link2 link/../real sublink/.. link/sub/../d2 link/missing/x link/sub/missing loopa/x loopa real/up/sub real/up link/./sub link2/sub/. sublink sublink/x} {
            \\    lappend out [string range [file normalize $d/$p] [string length $d/] end]
            \\}
            \\set out
        )),
    );
}

test "file link, readlink, attributes, and a new mtime and atime in host mode and the root folder" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-attr-test]; file delete -force $d; file mkdir $d; close [open $d/n.txt w]"));
    // The test moves its root into the folder, so the delete runs in a
    // host interpreter of its own.
    defer testkit.removeOwn("ztcl-attr-test");
    const top = try std.testing.allocator.dupe(u8, try it.str(try it.eval("pwd")));
    defer std.testing.allocator.free(top);
    try std.testing.expectEqualStrings("1700000000 1600000000 1700000000", try it.str(try it.eval("list [file mtime $d/n.txt 1700000000] [file atime $d/n.txt 1600000000] [file mtime $d/n.txt]")));
    try std.testing.expectEqualStrings("00600 00640 00744", try it.str(try it.eval("file attributes $d/n.txt -permissions 0600; set r [file attributes $d/n.txt -perm]; file attributes $d/n.txt -permissions rw-r-----; lappend r [file attributes $d/n.txt -permissions]; file attributes $d/n.txt -permissions u+wx,o+r; lappend r [file attributes $d/n.txt -permissions]")));
    try std.testing.expectEqualStrings("-group -owner -permissions", try it.str(try it.eval("dict keys [file attributes $d/n.txt]")));
    try std.testing.expectEqualStrings("n.txt n.txt n.txt", try it.str(try it.eval("cd $d; list [file link -symbolic lnk n.txt] [file readlink lnk] [file link lnk]")));
    // The SELinux policy of Android refuses a hard link to the shell and to an app.
    if (comptime !@import("builtin").abi.isAndroid()) try std.testing.expectEqualStrings("n.txt 2", try it.str(try it.eval("list [file link -hard h n.txt] [file stat n.txt s; set s(nlink)]")));
    const errs = [_][3][]const u8{
        .{ "file link -symbolic lnk n.txt", "could not create new link \"lnk\": that path already exists", "POSIX EEXIST {file already exists}" },
        .{ "file link -symbolic l2 nope.txt", "could not create new link \"l2\": target \"nope.txt\" doesn't exist", "POSIX ENOENT {no such file or directory}" },
        .{ "file readlink n.txt", "could not read link \"n.txt\": invalid argument", "POSIX EINVAL {invalid argument}" },
        .{ "file link -bogus a b", "bad option \"-bogus\": must be -symbolic or -hard", "TCL LOOKUP INDEX option -bogus" },
        .{ "file attributes n.txt -bogus", "bad option \"-bogus\": must be -group, -owner, or -permissions", "TCL LOOKUP INDEX option -bogus" },
        .{ "file attributes n.txt -permissions zz", "unknown permission string format \"zz\"", "TCL VALUE PERMISSION" },
        .{ "file attributes n.txt -owner nosuchuserx", "could not set owner for file \"n.txt\": user \"nosuchuserx\" does not exist", "TCL OPERATION SETOWN NO_USER" },
        .{ "file mtime nope.txt 5", "could not read \"nope.txt\": no such file or directory", "POSIX ENOENT {no such file or directory}" },
    };
    for (errs) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings(c[2], try it.str(it.error_code));
    }
    // A symbolic link of the host in a root folder, to a file outside it.
    _ = try it.eval("close [open out.txt w]; file attributes out.txt -permissions 0644; file mkdir jail; file link -symbolic jail/esc [file join [pwd] out.txt]");
    // The root folder makes no links and shows the text of none.
    _ = try it.eval("cd ../..");
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test"));
    try std.testing.expectError(error.TclError, it.eval("file link -symbolic l3 n.txt"));
    try std.testing.expectEqualStrings("could not create new link \"l3\": links are not available in the root folder", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("file readlink lnk"));
    try std.testing.expectEqualStrings("could not read link \"lnk\": invalid argument", try it.str(it.result));
    try std.testing.expectEqualStrings("1700000000", try it.str(try it.eval("file mtime n.txt 1700000000")));
    // A change through a symbolic link of the host stays inside the root.
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test/jail"));
    try std.testing.expectError(error.TclError, it.eval("file attributes esc -permissions 0600"));
    try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), ": permission denied"));
    // The path of a kernel with no fchmodat2: a descriptor with O_PATH
    // and O_NOFOLLOW, and the /proc/self/fd name of it.
    if (@import("builtin").os.tag == .linux) {
        tcl.fileattr.test_no_fchmodat2 = true;
        defer tcl.fileattr.test_no_fchmodat2 = false;
        try std.testing.expectError(error.TclError, it.eval("file attributes esc -permissions 0600"));
        try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), ": permission denied"));
        try std.testing.expectEqualStrings("00700", try it.str(try it.eval("close [open in.txt w]; file attributes in.txt -permissions 0700; file attributes in.txt -permissions")));
    }
    // A new time goes to the link itself.
    try std.testing.expectEqualStrings("5", try it.str(try it.eval("file mtime esc 5")));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test"));
    try std.testing.expectEqualStrings("00644", try it.str(try it.eval("file attributes out.txt -permissions")));
    try std.testing.expect(!std.mem.eql(u8, "5", try it.str(try it.eval("file mtime out.txt"))));
}

test "readFile, writeFile, and foreachLine exist in 9.1 only, and read and write a file" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "lsort [info commands *File*]", "readFile writeFile" },
        // A new name of the command works too.
        .{ "rename readFile slurp; writeFile tip670.txt x; set r [slurp tip670.txt]; rename slurp readFile; set r", "x" },
        .{ "writeFile tip670.txt \"one\\ntwo\\n\"", "" },
        .{ "readFile tip670.txt", "one\ntwo\n" },
        .{ "readFile tip670.txt t", "one\ntwo\n" },
        .{ "set out {}; foreachLine line tip670.txt {lappend out <$line>}; set out", "<one> <two>" },
        // break ends the loop, continue goes to the next line, and the
        // variable is a variable of the caller.
        .{ "set out {}; foreachLine l tip670.txt {if {$l eq \"one\"} continue; lappend out $l; break}; list $out $l", "two two" },
        .{ "proc p {} {foreachLine x tip670.txt {append r $x}; set r}; p", "onetwo" },
        // The binary mode writes and reads the bytes with no translation.
        .{ "writeFile tip670.bin binary \\x00\\xff\\r\\n; binary scan [readFile tip670.bin b] H* h; set h", "00ff0d0a" },
        .{ "writeFile tip670.txt text x; readFile tip670.txt", "x" },
        .{ "catch {readFile tip670.txt bogus} m o; list $m [dict get $o -errorcode]", "{bad mode \"bogus\": must be binary or text} {TCL LOOKUP MODE bogus}" },
        .{ "catch {writeFile tip670.txt x y} m; set m", "bad mode \"x\": must be binary or text" },
        .{ "catch {readFile tip670.txt {}} m; set m", "ambiguous mode \"\": must be binary or text" },
        .{ "catch {readFile} m; set m", "wrong # args: should be \"readFile filename ?mode?\"" },
        .{ "catch {writeFile a} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"writeFile filename ?mode? data\"} {TCL WRONGARGS}" },
        .{ "catch {foreachLine a b} m; set m", "wrong # args: should be \"foreachLine varName filename body\"" },
        .{ "catch {readFile tip670-none.txt} m; string match {couldn't open \"tip670-none.txt\": *} $m", "1" },
        // An error of the body closes the file: each channel is gone.
        .{ "set before [chan names]; catch {foreachLine l tip670.txt {error boom}} m; list $m [expr {[chan names] eq $before}]", "boom 1" },
        .{ "file delete tip670.txt tip670.bin", "" },
    };
    for (cases) |c| {
        const got = it.str(it.eval(c[0]) catch |e| {
            std.debug.print("{s}: {s}: {s}\n", .{ c[0], @errorName(e), it.str(it.result) catch "" });
            return e;
        }) catch "";
        try std.testing.expectEqualStrings(c[1], got);
    }
    // 8.6 has no such command, and a proc of the script stays.
    _ = try it.eval("proc writeFile {args} {return mine}");
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("writeFile", try it.str(try it.eval("lsort [info commands *File*]")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands foreachLine")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("mine readFile", try it.str(try it.eval("list [writeFile] [info commands readFile]")));
}

test "the file procs of 9.1 give an error of open with no capability" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("invalid command name \"open\"", try it.str(try it.eval("catch {readFile x} m; set m")));
    try std.testing.expectEqualStrings("invalid command name \"open\"", try it.str(try it.eval("catch {writeFile x y} m; set m")));
    try std.testing.expectEqualStrings("invalid command name \"open\"", try it.str(try it.eval("catch {foreachLine l x {}} m; set m")));
}

test "info hostname gives localhost with no capability" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A script with no capability reads no name of the host.
    try std.testing.expectEqualStrings("localhost", try it.str(try it.eval("info hostname")));
    try std.testing.expectEqualStrings("wrong # args: should be \"info hostname\"", try it.str(try it.eval("catch {info hostname x} m; set m")));
    // A capability that reads no fact of the network or the environment
    // changes no value.
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.clock) | @backingInt(cap.package));
    try std.testing.expectEqualStrings("localhost", try it.str(try it.eval("info hostname")));
    // With `env`, a system with uname gives its node name, which is no
    // empty text.
    try it.allow(@backingInt(cap.env));
    try std.testing.expect((try it.str(try it.eval("info hostname"))).len > 0);
}

test "dict set and dict unset take a key path of 100,000 keys" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A call for each key ran off the native stack with such a path.
    _ = try it.eval("set d a; for {set i 0} {$i < 100000} {incr i} {set d [dict create k $d]}; set keys [lrepeat 100000 k]");
    try std.testing.expectEqualStrings("z", try it.str(try it.eval("dict set d {*}$keys z; dict get $d {*}$keys")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("dict unset d {*}$keys; dict exists $d {*}$keys")));
    // The rules of a short path stay: a new path gets its dicts, a
    // missing last key is no error, and a missing key before it is one.
    try std.testing.expectEqualStrings("x 2 a {b {c 1}}", try it.str(try it.eval("set e {x 2}; dict set e a b c 1; set e")));
    try std.testing.expectEqualStrings("x 2 a {b {c 1 d 3}}", try it.str(try it.eval("dict set e a b d 3; set e")));
    try std.testing.expectEqualStrings("x 2 a {b {d 3}}", try it.str(try it.eval("dict unset e a b c; set e")));
    try std.testing.expectEqualStrings("x 2 a {b {d 3}}", try it.str(try it.eval("dict unset e a b nope; set e")));
    try std.testing.expectEqualStrings("key \"nope\" not known in dictionary", try it.str(try it.eval("catch {dict unset e a nope c} m; set m")));
    try std.testing.expectEqualStrings("missing value to go with key", try it.str(try it.eval("catch {dict set e x y z 1} m; set m")));
}

test "a variable reference has a limit of 200 nested array indexes" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A call for each level ran off the native stack with 100,000 levels.
    try std.testing.expectEqualStrings("too many nested array indexes", try it.str(try it.eval("catch {subst [string repeat {$a(} 100000]} r; set r")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {eval \"set q \\\"[string repeat {$a(} 100000]\\\"\"} r")));
    // 200 levels parse, and 201 do not.
    _ = try it.eval("set a(x) x; set deep x; for {set i 0} {$i < 199} {incr i} {set deep \"\\$a($deep)\"}");
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("subst \"\\$a($deep)\"")));
    try std.testing.expectEqualStrings("too many nested array indexes", try it.str(try it.eval("catch {subst \"\\$a(\\$a($deep))\"} r; set r")));
    // The count goes back after each index: 300 indexes side by side.
    try std.testing.expectEqualStrings("300", try it.str(try it.eval("string length [subst [string repeat {$a(x)} 300]]")));
}

test "oo::define mixin refuses a class that has the class as an ancestor" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Two classes that are mixins of each other made the walk of the
    // ancestors run with no end.
    _ = try it.eval("oo::class create M1; oo::class create M2 {mixin M1}");
    try std.testing.expectEqualStrings("{may not mix a class into itself} {TCL OO SELF_MIXIN}", try it.str(try it.eval("catch {oo::define M1 mixin M2} m o; list $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {[M1 new] foo}")));
    // A subclass as a mixin of its superclass is a cycle too, and a
    // cycle of three classes.
    _ = try it.eval("oo::class create A; oo::class create B {superclass A}");
    try std.testing.expectEqualStrings("may not mix a class into itself", try it.str(try it.eval("catch {oo::define A mixin B} m; set m")));
    _ = try it.eval("oo::class create C1; oo::class create C2 {mixin C1}; oo::class create C3 {mixin C2}");
    try std.testing.expectEqualStrings("may not mix a class into itself", try it.str(try it.eval("catch {oo::define C1 mixin C3} m; set m")));
    try std.testing.expectEqualStrings("may not mix a class into itself", try it.str(try it.eval("catch {oo::define C1 mixin C1} m; set m")));
    // A mixin with no cycle works, and a call of it runs.
    _ = try it.eval("oo::class create Hello {method hi {} {return hi}}; oo::class create User {mixin Hello}");
    try std.testing.expectEqualStrings("hi", try it.str(try it.eval("[User new] hi")));
}

test "the pages of a ztcl::vt terminal count toward the memory limit" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::vt");
    // A terminal has pages from its start, and `delete` gives them back.
    // The time of a new line in a Debug build is about the same for each
    // width, so the terminal is wide: each line has more bytes of pages.
    const before = it.memUsed();
    _ = try it.eval("set t [ztcl::vt new -size {2000 50} -scrollback 1000000]");
    const with_term = it.memUsed();
    try std.testing.expect(with_term > before + 100_000);
    // 200 lines of 199 characters make scrollback pages, and the count
    // goes up with them.
    _ = try it.eval("set s [string repeat \"[string repeat x 199]\n\" 200]; ztcl::vt feed $t $s; ztcl::vt feed $t $s");
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("expr {[ztcl::vt scrollback $t] > 300}")));
    const with_pages = it.memUsed();
    try std.testing.expect(with_pages > with_term + 1_000_000);
    _ = try it.eval("ztcl::vt delete $t");
    try std.testing.expect(it.memUsed() + 1_000_000 < with_pages);
    // With a limit, the pages stop the script: before, the terminal went
    // on to gigabytes with a limit of 10 MB.
    it.mem_limit = it.memUsed() + (10 << 20);
    try std.testing.expectError(error.TclError, it.eval("set t [ztcl::vt new -size {2000 50} -scrollback 1000000]; set s [string repeat \"[string repeat x 199]\n\" 200]; for {set i 0} {$i < 3000} {incr i} {ztcl::vt feed $t $s}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
    try std.testing.expect(it.memUsed() < (64 << 20));
}

test "lseq gives an error for a range or a count above the limit of a list" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const too_long = "max length of a Tcl list exceeded";
    // The length of each range does not fit in 64 bits, or the division
    // by -1 overflowed: a release build ended with SIGFPE for the first.
    for ([_][]const u8{
        "lseq 0 to -9223372036854775808 by -1",
        "lseq 0 9223372036854775807",
        "lseq 0 to 9223372036854775807 by 1",
        "lseq -9223372036854775808 9223372036854775807",
        "lseq 9223372036854775807 to -9223372036854775808 by -1",
        "lseq 1 count 1e308",
        "lseq 1 count inf",
        "lseq 0 count 16777217",
    }) |script| {
        const text = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s}}} r; set r", .{script});
        defer std.testing.allocator.free(text);
        try std.testing.expectEqualStrings(too_long, try it.str(try it.eval(text)));
    }
    // The ends of the range of 64 bits with a short list.
    try std.testing.expectEqualStrings("9223372036854775805 9223372036854775806 9223372036854775807", try it.str(try it.eval("lseq 9223372036854775805 9223372036854775807")));
    try std.testing.expectEqualStrings("-9223372036854775807 -9223372036854775808", try it.str(try it.eval("lseq -9223372036854775807 to -9223372036854775808 by -1")));
    // A count below 1 gives no element.
    try std.testing.expectEqualStrings("{} {} {1.0 2.0}", try it.str(try it.eval("list [lseq 1 count -inf] [lseq 1 count 0.5] [lseq 1 count 2.9]")));
}

test "an index at the edge of 64 bits does not overflow in the list and string commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // The index is the largest 64-bit integer, and each command added 1
    // before its clamp: a panic with safety checks, and a wrong result
    // with none.
    const cases = [_][2][]const u8{
        .{ "linsert {a b c} end+9223372036854775807 x", "a b c x" },
        .{ "lreplace {a b c d} 0 9223372036854775807 x", "x" },
        .{ "set L {a b c}; ledit L 0 9223372036854775807 x; set L", "x" },
        .{ "string insert abc end+9223372036854775807 x", "abcx" },
        .{ "string last b abcb 9223372036854775807", "3" },
        // The same commands inside the range.
        .{ "linsert {a b c} end x", "a b c x" },
        .{ "linsert {a b c} end-1 x", "a b x c" },
        .{ "lreplace {a b c d} 1 2 x", "a x d" },
        .{ "string insert abc end x", "abcx" },
        .{ "string insert abc end-1 x", "abxc" },
        .{ "string last b abcb 2", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "the word break commands take a start at the edge of 64 bits" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The runner follows Tcl 9.1, where the start is a 64-bit integer.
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

test "the string form of a list of 200,000 nested lists" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A call for each level ran off the native stack at about 40,000
    // levels. A list of one element with no space has the text of its
    // element, so the text of each level is `a`.
    _ = try it.eval("set l a; for {set i 0} {$i < 200000} {incr i} {set l [list $l]}");
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("string length $l")));
    // The hash of a dict key needs the string form too.
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("set x {}; dict set x $l 1; list [dict size $x] [dict get $x a]")));
    // The text of nested lists with braces, numbers, and empty elements.
    try std.testing.expectEqualStrings("a {b {{c d} 1.5 2}} {} {e f}", try it.str(try it.eval("list a [list b [list {c d} 1.5 2]] {} \"e f\"")));
    try std.testing.expectEqualStrings("{{{a b} x} x} x", try it.str(try it.eval("set m {a b}; for {set i 0} {$i < 3} {incr i} {set m [list $m x]}; set m")));
    // 2,000 levels with two elements each: 2 braces and ` x` for a level.
    try std.testing.expectEqualStrings("8003", try it.str(try it.eval("set m {a b}; for {set i 0} {$i < 2000} {incr i} {set m [list $m x]}; string length $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("expr {[lindex $m 0 0 0 0] eq [lindex [lindex [lindex [lindex $m 0] 0] 0] 0]}")));
}

test "the sweep of the script cache leaves no tombstone" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Each pass evaluates a new text, and each collection removes the
    // dead texts from the cache. A remove left a tombstone, the table
    // never grew, and a lookup read a long run of slots: 200,000 passes
    // were 21 times slower than in tclsh.
    _ = try it.eval("proc main {} {set n 0; for {set i 0} {$i < 30000} {incr i} {eval \"incr n $i\"; expr \"$i + 1\"}; return $n}");
    try std.testing.expectEqualStrings("449985000", try it.str(try it.eval("main")));
    inline for (.{ &it.script_cache, &it.expr_cache }) |map| {
        var tombstones: usize = 0;
        if (map.metadata) |m| for (m[0..map.capacity()]) |slot| {
            if (slot.isTombstone()) tombstones += 1;
        };
        try std.testing.expectEqual(@as(usize, 0), tombstones);
    }
}

test "the end of an object removes its two commands, also after a rename" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The end of an object finds its command and its `my` by name, and
    // walks the command table only when one of them has a new name or is
    // gone.
    const script =
        \\oo::class create C {method hi {} {return hi}; destructor {lappend ::log x}}
        \\set log {}; set r {}
        \\set o [C new]; set ns [info object namespace $o]
        \\lappend r [$o hi] [llength [info commands $o]] [llength [info commands ${ns}::my]]
        \\$o destroy
        \\lappend r [llength [info commands $o]] [llength [info commands ${ns}::my]] [namespace exists $ns] [info object isa object $o]
        \\set o [C new]; set ns [info object namespace $o]
        \\rename $o ::foo
        \\lappend r [foo hi]
        \\foo destroy
        \\lappend r [llength [info commands ::foo]] [llength [info commands ${ns}::my]] [namespace exists $ns]
        \\set o [C new]; set ns [info object namespace $o]
        \\rename ${ns}::my ${ns}::mine
        \\$o destroy
        \\lappend r [llength [info commands $o]] [llength [info commands ${ns}::mine]] [namespace exists $ns]
        \\set o [C new]; set ns [info object namespace $o]
        \\rename ${ns}::my {}
        \\$o destroy
        \\lappend r [llength [info commands $o]] [namespace exists $ns]
        \\set o [C new]
        \\rename $o {}
        \\lappend r [llength [info commands $o]] [info object isa object $o]
        \\C create named; set a [C new]; set b [C new]; set c [C new]
        \\$b destroy; $a destroy
        \\lappend r [llength [info class instances C]] [expr {$c in [info class instances C]}] [named hi] [llength $log]
        \\proc $o {} {return proc}
        \\set p [C new]; $p destroy
        \\lappend r [$o]
        \\C destroy
        \\lappend r [llength [info commands named]] [llength [info commands $c]] [llength $log]
        \\set r
    ;
    try std.testing.expectEqualStrings("hi 1 1 0 0 0 0 hi 0 0 0 0 0 0 0 0 0 0 2 1 hi 7 proc 0 0 10", try it.str(try it.eval(script)));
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

test "ztcl::vt counts the work of a control sequence by the cells that it changes" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    const Scan = tcl.vt.Scan;
    const full: usize = 100 * 50 * 4;
    // Text: its bytes, and a part of a line feed for the wrap.
    var s: Scan = .{};
    try std.testing.expectEqual(@as(usize, 100 + 100 * (50 * 8 / 100)), s.cost(&@as([100]u8, @splat('x')), 100, 50));
    // A scroll, an insert of lines, an erase, a fill, and a reset: each
    // cell of the screen.
    for ([_][]const u8{ "\x1b[65535S", "\x1b[3T", "\x1b[L", "\x1b[2M", "\x1b[2J", "\x1b#8", "\x1bc", "\x1bM", "\x1bD", "\x1b[?1049h", "\x1b[?3l" }) |seq| {
        s = .{};
        std.testing.expectEqual(seq.len + full, s.cost(seq, 100, 50)) catch |e| {
            std.debug.print("in: {x}\n", .{seq});
            return e;
        };
    }
    // CSI as a C1 control in UTF-8. Its first byte counts as a character.
    s = .{};
    try std.testing.expectEqual(@as(usize, 4 + 4 + full), s.cost("\xc2\x9b5S", 100, 50));
    // The same sequence in two chunks.
    s = .{};
    try std.testing.expectEqual(@as(usize, 8 + full), s.cost("\x1b[65", 100, 50) + s.cost("535S", 100, 50));
    // A sequence that changes one line or no cell: one line.
    for ([_][]const u8{ "\x1b[31m", "\x1b[5;5H", "\x1b[K", "\x1b[4h" }) |seq| {
        s = .{};
        try std.testing.expectEqual(seq.len + 100 * 4, s.cost(seq, 100, 50));
    }
    // REP: the count of its parameter, at most 65,535.
    s = .{};
    try std.testing.expectEqual(@as(usize, 6 + 300 * 8), s.cost("\x1b[300b", 100, 50));
    s = .{};
    try std.testing.expectEqual(@as(usize, 13 + 65535 * 8), s.cost("\x1b[9999999999b", 100, 50));
    // A line feed: the rows, and more after a sequence set the margins.
    s = .{};
    try std.testing.expectEqual(@as(usize, 1 + 50 * 8), s.cost("\n", 100, 50));
    _ = s.cost("\x1b[2;40r", 100, 50);
    try std.testing.expectEqual(@as(usize, 1 + 50 * 256), s.cost("\n", 100, 50));
    // A line feed in a sequence runs too.
    s = .{};
    try std.testing.expectEqual(@as(usize, 5 + 50 * 8 + 100 * 4), s.cost("\x1b[\n1m", 100, 50));
}

test "ztcl::vt feed and resize pay compute units for the cells of the screen" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // 20 scrolls of a screen of 4,096 by 64 cells: 256 units for each
    // one. One compute unit paid for the full feed before. The time of a
    // scroll in a Debug build grows with the rows, and the units grow
    // with the cells, so the screen has few rows.
    _ = try it.eval(
        \\package require ztcl::vt
        \\set t [ztcl::vt new -size {4096 64} -scrollback 0]
        \\set s [string repeat "\x1b\[65535S" 20]
    );
    it.compute_limit = 2000;
    try std.testing.expectError(error.TclError, it.eval("ztcl::vt feed $t $s"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    it.compute_limit = 100_000;
    _ = try it.eval("set t2 [ztcl::vt new -size {4096 64} -scrollback 0]");
    it.compute_limit = 100_000;
    _ = try it.eval("ztcl::vt feed $t2 $s");
    try std.testing.expect(it.compute_limit < 100_000 - 20 * 256);
    try std.testing.expect(it.compute_limit > 100_000 - 21 * 256 - 100);
    // Text on a small screen: far less than one unit for a line.
    it.compute_limit = 100_000;
    _ = try it.eval("set u [ztcl::vt new -size {80 24}]; ztcl::vt feed $u [string repeat \"hello world\\r\\n\" 1000]");
    try std.testing.expect(it.compute_limit > 100_000 - 200);
    // A resize pays for the cells of both sizes.
    it.compute_limit = 100;
    try std.testing.expectError(error.TclError, it.eval("ztcl::vt resize $u 2000 2000"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
}

test "an ensemble with no map finds an exact subcommand with one lookup" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const script =
        \\namespace eval ::e {
        \\    namespace export a* b
        \\    namespace ensemble create
        \\    proc alpha {x} {return alpha:$x}
        \\    proc alps {x} {return alps:$x}
        \\    proc b {} {return b}
        \\    proc hidden {} {return hidden}
        \\    namespace eval sub { proc deep {} {return deep} }
        \\}
        \\set r {}
        \\foreach s {{e alpha 1} {e alps 2} {e b} {e alph 3} {e al 4} {e hidden} {e sub::deep} {e {}} {e nope}} {
        \\    lappend r [catch $s m] $m
        \\}
        \\rename ::e::b {}
        \\lappend r [catch {e b} m] $m
        \\proc ::e::b {} {return newb}
        \\lappend r [catch {e b} m] $m
        \\namespace eval ::e { namespace export hidden }
        \\lappend r [catch {e hidden} m] $m
        \\namespace ensemble configure e -subcommands {alpha hidden}
        \\lappend r [catch {e b} m] $m [catch {e hidden} m] $m
        \\namespace ensemble configure e -subcommands {} -map {b ::e::alps}
        \\lappend r [catch {e b 9} m] $m [catch {e alpha 1} m] $m
        \\join $r |
    ;
    const want = "0|alpha:1|0|alps:2|0|b|0|alpha:3" ++
        "|1|unknown or ambiguous subcommand \"al\": must be alpha, alps, or b" ++
        "|1|unknown or ambiguous subcommand \"hidden\": must be alpha, alps, or b" ++
        "|1|unknown or ambiguous subcommand \"sub::deep\": must be alpha, alps, or b" ++
        "|1|unknown or ambiguous subcommand \"\": must be alpha, alps, or b" ++
        "|1|unknown or ambiguous subcommand \"nope\": must be alpha, alps, or b" ++
        "|1|unknown or ambiguous subcommand \"b\": must be alpha, or alps" ++
        "|0|newb|0|hidden" ++
        "|1|unknown or ambiguous subcommand \"b\": must be alpha, or hidden|0|hidden" ++
        "|0|alps:9|1|unknown or ambiguous subcommand \"alpha\": must be b";
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    // A call with an exact name does not pay for a walk of the command
    // table: with 5,000 other commands, 100 calls use few compute units.
    _ = try it.eval("for {set j 0} {$j < 5000} {incr j} {proc p$j {} {}}; namespace ensemble configure e -map {}");
    it.compute_limit = 3000;
    try std.testing.expectEqualStrings("alpha:99", try it.str(try it.eval("for {set i 0} {$i < 100} {incr i} {set v [e alpha $i]}; set v")));
}

test "upvar, namespace upvar, and global in a namespace eval make a variable of the namespace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        // The three results of the issue: `x 1`, `x 1`, and 1 in tclsh.
        .{ "namespace eval a {variable ids {x 1}}; namespace eval b {upvar #0 ::a::ids ids}; set b::ids", "x 1" },
        .{ "namespace eval c {namespace upvar ::a ids ids}; set c::ids", "x 1" },
        .{ "proc p {} {return [dict exists $c::ids x]}; p", "1" },
        // The link stays for a later `namespace eval`, and the namespace
        // lists it.
        .{ "namespace eval b {set ids}", "x 1" },
        .{ "list [info exists b::ids] [info exists ::b::ids] [info vars b::*]", "1 1 ::b::ids" },
        // A write through the link changes the variable that it names.
        .{ "set b::ids {y 2}; set a::ids", "y 2" },
        .{ "namespace eval b {lappend ids z}; set a::ids", "y 2 z" },
        // `upvar 0`, `global`, and a link on a variable of `variable`.
        .{ "namespace eval d {upvar 0 ::a::ids other}; set d::other", "y 2 z" },
        .{ "namespace eval e {global gx; set gx 5}; list [set e::gx] [set ::gx]", "5 5" },
        .{ "namespace eval f {variable v; upvar #0 ::a::ids v}; set f::v", "y 2 z" },
        // A variable with a value is no link.
        .{ "namespace eval g {variable w 1}; catch {namespace eval g {upvar #0 ::a::ids w}} m; set m", "variable \"w\" already exists" },
        // The end of the namespace of the link keeps the other variable.
        .{ "namespace delete b; list [info exists b::ids] [set a::ids]", "0 {y 2 z}" },
        // In a proc, a link is a local variable, as before.
        .{ "proc q {} {upvar #0 ::a::ids ids; return $ids}; list [q] [info exists ::ids]", "{y 2 z} 0" },
        .{ "namespace eval h {proc r {} {upvar #0 ::a::ids ids; return $ids}}; list [h::r] [info exists h::ids]", "{y 2 z} 0" },
    };
    for (cases) |c| {
        std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0]))) catch |e| {
            std.debug.print("in: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "ensembles: a wrong # args of the target has the words of the call" {
    // As Tcl (namespace-50.*): the target and the parameters that the
    // ensemble inserted become the name of the ensemble, its parameters,
    // and the full name of the subcommand.
    try check(&.{
        .{ "namespace ensemble create -command a -map {b {bb foo}}; proc bb {c d {e f} args} {}; a b", "!wrong # args: should be \"a b d ?e? ?arg ...?\"" },
        .{ "namespace ensemble create -command a2 -map {b {string is}}; a2 b boolean", "!wrong # args: should be \"a2 b class ?-strict? ?-failindex var? str\"" },
        .{ "proc bar {ev} {}; namespace ensemble create -command launch -map {event bar}; launch ev", "!wrong # args: should be \"launch event ev\"" },
        .{ "proc target {x y} {}; namespace ensemble create -command e2 -map {s2 target}; namespace ensemble create -command e1 -map {s1 e2} -parameters foo; e1 s s1 a", "!wrong # args: should be \"e1 s2 s1 x y\"" },
        .{ "proc t2 {} {}; namespace ensemble create -command e3 -map {s t2} -parameters {{a b}}; e3", "!wrong # args: should be \"e3 {a b} subcommand ?arg ...?\"" },
        // The error of a command that the target runs keeps its message.
        .{ "proc inner {} {set}; namespace ensemble create -command e4 -map {go inner}; e4 go", "!wrong # args: should be \"set varName ?newValue?\"" },
    });
}

test "ensembles: the target runs in the namespace of the caller" {
    // As Tcl (namespace-46.6): the map names the target in the namespace
    // of the ensemble, and the target runs in the namespace of the caller.
    try check(&.{
        .{ "namespace eval ns {namespace ensemble create -map {to ::rename}}; ns to ns foo; foo to foo bar; list [info commands foo] [info commands bar] [info commands ns::*]", "{} bar {}" },
        .{ "namespace eval m {proc here {} {namespace current}; namespace ensemble create -map {h here w {::namespace current}}}; list [m h] [m w]", "::m ::" },
    });
}

test "ensembles: the unknown handler gets the full name of the ensemble" {
    // As Tcl (namespace-47.5): the first word after the handler is the
    // full name of the ensemble, as typed or not.
    try check(&.{
        .{ "proc h {args} {set ::got $args; list}; namespace ensemble create -command foo -map {} -unknown h; catch {foo bar}; set got", "::foo bar" },
        .{ "namespace eval q {proc h {args} {set ::got2 $args; list}; namespace ensemble create -command e -map {} -unknown ::q::h}; catch {q::e x}; set got2", "::q::e x" },
    });
}

test "info frame: levels, places, and coroutines" {
    try check(&.{
        .{ "info frame", "1" },
        .{ "proc f {} {info frame}; f", "2" },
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

test "the collector keeps the scripts of the levels of info frame" {
    try gcSame(
        \\set r {}
        \\for {set i 0} {$i < 20} {incr i} {
        \\    eval [list proc p$i {} {set junk [string repeat x 50]; info frame 0}]
        \\    set junk [string repeat x 60]
        \\    lappend r [dict get [p$i] line] [info frame]
        \\}
        \\proc q {} {eval {set x [string repeat y 40]; proc g {} {string repeat w 30; info frame 0}; g}}
        \\lappend r [q] [eval {string repeat z 30; info frame}]
        \\set r
    , 1);
}

test "file readlink on Windows gives the target of a junction, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-readlink-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const target = try std.fmt.allocPrint(a, "{s}\\target", .{base});
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, base)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, target)).ptr, null) != 0);
    try WinFs.writeNew(a, try std.fmt.allocPrint(a, "{s}\\f.txt", .{target}), "x");
    try WinFs.junction(a, try std.fmt.allocPrint(a, "{s}\\junc", .{base}), target);
    defer {
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, std.fmt.allocPrint(a, "{s}\\junc", .{base}) catch unreachable) catch unreachable).ptr);
        _ = WinFs.DeleteFileW((WinFs.w(a, std.fmt.allocPrint(a, "{s}\\f.txt", .{target}) catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, target) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, base) catch unreachable).ptr);
    }

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\set out {{}}
        \\foreach n {{junc target target/f.txt nope}} {{
        \\    set r [catch {{file readlink $d/$n}} m o]
        \\    lappend out $r [expr {{$r ? [lindex [dict get $o -errorcode] 1] : $m}}]
        \\}}
        \\set out
    , .{base});
    const got = try it.str(try it.eval(script));
    const want = try std.fmt.allocPrint(a, "0 {{{s}}} 1 EINVAL 1 ENOTDIR 1 ENOENT", .{target});
    try std.testing.expectEqualStrings(want, got);

    // In a root folder, a junction reads as a folder that is no link.
    var jail: tcl.Interp = undefined;
    try jail.init(std.testing.allocator);
    defer jail.deinit();
    try jail.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&jail, base);
    try std.testing.expectEqualStrings("1 {POSIX EINVAL {invalid argument}}", try jail.str(try jail.eval("list [catch {file readlink junc} m o] [dict get $o -errorcode]")));
}

test "file link on Windows makes a junction, a hard link, and a symbolic link, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-link-test]; file delete -force $d; file mkdir $d/dir; set f [open $d/dir/in.txt w]; puts -nonewline $f in; close $f; set f [open $d/n.txt w]; puts -nonewline $f x; close $f; set top [pwd]; cd $d"));
    defer testkit.removeOwn("ztcl-link-test");
    defer _ = it.eval("cd $top") catch {};
    // A folder gets a junction with the absolute path of the folder, also
    // with -symbolic; a file gets a hard link.
    try std.testing.expectEqualStrings("dir link 1 1 dir 1 n.txt 2 file x", try it.str(try it.eval(
        \\list [file link j dir] [file type j] [file isdirectory j] \
        \\    [expr {[file readlink j] eq [file nativename $d/dir]}] \
        \\    [file link -symbolic j2 dir] [file exists j2/in.txt] \
        \\    [file link h n.txt] [file stat n.txt s; set s(nlink)] [file type h] \
        \\    [set f [open h]; set x [read $f]; close $f; set x]
    )));
    const errs = [_][3][]const u8{
        .{ "file link -hard j3 dir", "could not create new link \"j3\" pointing to \"dir\": illegal operation on a directory", "POSIX EISDIR {illegal operation on a directory}" },
        .{ "file link h n.txt", "could not create new link \"h\": that path already exists", "POSIX EEXIST {file already exists}" },
        .{ "file link x.txt nope.txt", "could not create new link \"x.txt\": target \"nope.txt\" doesn't exist", "POSIX ENOENT {no such file or directory}" },
        .{ "file readlink h", "could not read link \"h\": not a directory", "POSIX ENOTDIR {not a directory}" },
    };
    for (errs) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings(c[2], try it.str(it.error_code));
    }
    // A delete of the junction keeps the files of the folder.
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("file delete j j2; list [file exists j] [file exists dir/in.txt]")));
    // A symbolic link to a file needs the privilege or the developer
    // mode of Windows: with neither, the test skips this part.
    if (it.eval("file link -symbolic s n.txt")) |_| {
        try std.testing.expectEqualStrings("link x 1", try it.str(try it.eval("list [file type s] [set f [open s]; set x [read $f]; close $f; set x] [catch {file readlink s}]")));
    } else |_| {
        try std.testing.expectEqualStrings("POSIX EACCES {permission denied}", try it.str(it.error_code));
    }
}

test "file delete on Windows removes a junction and keeps its target, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-deljunc-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, dir: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ dir, rest });
        }
    }.p;
    const mkdir = struct {
        fn f(x: std.mem.Allocator, path: []const u8) !void {
            if (WinFs.CreateDirectoryW((try WinFs.w(x, path)).ptr, null) == 0) return error.TestUnexpectedResult;
        }
    }.f;
    // base\outside\keep.txt, and the trees of each case.
    const outside = try at(a, base, "outside");
    try mkdir(a, base);
    try mkdir(a, outside);
    try WinFs.writeNew(a, try at(a, outside, "keep.txt"), "keep");
    // A junction to the outside folder.
    try mkdir(a, try at(a, base, "one"));
    try WinFs.junction(a, try at(a, base, "one\\j"), outside);
    // A junction two folders down.
    try mkdir(a, try at(a, base, "nested"));
    try mkdir(a, try at(a, base, "nested\\a"));
    try mkdir(a, try at(a, base, "nested\\a\\b"));
    try WinFs.junction(a, try at(a, base, "nested\\a\\b\\j"), outside);
    // A junction to its own parent: a loop.
    try mkdir(a, try at(a, base, "loop"));
    try mkdir(a, try at(a, base, "loop\\sub"));
    try WinFs.junction(a, try at(a, base, "loop\\sub\\up"), try at(a, base, "loop"));
    // A junction in a root folder.
    try mkdir(a, try at(a, base, "root"));
    try mkdir(a, try at(a, base, "root\\sub"));
    try WinFs.junction(a, try at(a, base, "root\\sub\\j"), outside);
    defer {
        for ([_][]const u8{ "root\\sub\\j", "root\\sub", "root", "outside" }) |rest| {
            const p = at(a, base, rest) catch unreachable;
            _ = WinFs.RemoveDirectoryW((WinFs.w(a, p) catch unreachable).ptr);
        }
        _ = WinFs.DeleteFileW((WinFs.w(a, at(a, base, "outside\\keep.txt") catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, base, "outside") catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, base) catch unreachable).ptr);
    }

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\set out [list [file type $d/one/j] [file isdirectory $d/one/j]]
        \\foreach t {{one nested loop}} {{
        \\    lappend out [catch {{file delete -force $d/$t}} m] [file exists $d/$t] [file exists $d/outside/keep.txt]
        \\}}
        \\set out
    , .{base});
    // tclsh 8.6.16 on Windows gives the same.
    try std.testing.expectEqualStrings("link 1 0 0 1 0 0 1 0 0 1", try it.str(try it.eval(script)));

    // In a root folder a junction stays an error, and its target stays.
    var jail: tcl.Interp = undefined;
    try jail.init(std.testing.allocator);
    defer jail.deinit();
    try jail.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&jail, try at(a, base, "root"));
    try std.testing.expectEqualStrings("1 1", try jail.str(try jail.eval("list [catch {file delete -force sub}] [file exists sub]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(try std.fmt.allocPrint(a, "file exists {{{s}/outside/keep.txt}}", .{base}))));
}

fn buildZone(_: ?*anyopaque, name: []const u8, a: std.mem.Allocator) ?[]const u8 {
    return tcl.tzdata.lookup(a, tcl.tzdata.data, name) catch null;
}

test "clock reads the zones of the build, also after the last change of a slim file" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.clock_host = .{ .now = fixedClock, .zone = buildZone };
    // Each line as tclsh 8.6.16 gives it. A slim file has the transitions
    // up to the last change of the rules of its zone, and the rule of its
    // footer gives the later times: 2030 and 2045 come from the footer.
    const want =
        \\Europe/Berlin -2422054408 1893-04-01 00:06:32 +0100 CET
        \\Europe/Berlin 646790400 1990-07-01 02:00:00 +0200 CEST
        \\Europe/Berlin 662688000 1991-01-01 01:00:00 +0100 CET
        \\Europe/Berlin 1909008000 2030-06-30 02:00:00 +0200 CEST
        \\Europe/Berlin 1924905600 2030-12-31 01:00:00 +0100 CET
        \\Europe/Berlin 2382220800 2045-06-28 02:00:00 +0200 CEST
        \\Europe/Berlin 2397945600 2045-12-27 01:00:00 +0100 CET
        \\America/New_York -2422054408 1893-03-31 18:06:32 -0500 EST
        \\America/New_York 646790400 1990-06-30 20:00:00 -0400 EDT
        \\America/New_York 662688000 1990-12-31 19:00:00 -0500 EST
        \\America/New_York 1909008000 2030-06-29 20:00:00 -0400 EDT
        \\America/New_York 1924905600 2030-12-30 19:00:00 -0500 EST
        \\America/New_York 2382220800 2045-06-27 20:00:00 -0400 EDT
        \\America/New_York 2397945600 2045-12-26 19:00:00 -0500 EST
        \\Australia/Sydney -2422054408 1893-04-01 09:11:24 +100452 LMT
        \\Australia/Sydney 646790400 1990-07-01 10:00:00 +1000 AEST
        \\Australia/Sydney 662688000 1991-01-01 11:00:00 +1100 AEDT
        \\Australia/Sydney 1909008000 2030-06-30 10:00:00 +1000 AEST
        \\Australia/Sydney 1924905600 2030-12-31 11:00:00 +1100 AEDT
        \\Australia/Sydney 2382220800 2045-06-28 10:00:00 +1000 AEST
        \\Australia/Sydney 2397945600 2045-12-27 11:00:00 +1100 AEDT
        \\Asia/Kolkata -2422054408 1893-04-01 04:27:42 +052110 MMT
        \\Asia/Kolkata 646790400 1990-07-01 05:30:00 +0530 IST
        \\Asia/Kolkata 662688000 1991-01-01 05:30:00 +0530 IST
        \\Asia/Kolkata 1909008000 2030-06-30 05:30:00 +0530 IST
        \\Asia/Kolkata 1924905600 2030-12-31 05:30:00 +0530 IST
        \\Asia/Kolkata 2382220800 2045-06-28 05:30:00 +0530 IST
        \\Asia/Kolkata 2397945600 2045-12-27 05:30:00 +0530 IST
    ;
    const got = try it.str(try it.eval(
        \\set out {}
        \\foreach z {Europe/Berlin America/New_York Australia/Sydney Asia/Kolkata} {
        \\    foreach t {-2422054408 646790400 662688000 1909008000 1924905600 2382220800 2397945600} {
        \\        lappend out "$z $t [clock format $t -timezone :$z -format {%Y-%m-%d %H:%M:%S %z %Z}]"
        \\    }
        \\}
        \\join $out \n
    ));
    try std.testing.expectEqualStrings(want, got);
    // A link and a name that the data does not have.
    try std.testing.expectEqualStrings("EDT", try it.str(try it.eval("clock format 1909008000 -timezone :US/Eastern -format %Z")));
    try std.testing.expectEqualStrings("1 {time zone \":Foo/Bar\" not found}", try it.str(try it.eval("list [catch {clock format 0 -timezone :Foo/Bar} m] $m")));
}

test "file copy copies a symbolic link as a link in host mode, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux and builtin.os.tag != .macos) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "copylinks");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set d {{{s}}}
        \\file mkdir $d/outside $d/tree/sub
        \\set f [open $d/outside/keep.txt w]; puts $f keep; close $f
        \\file link -symbolic $d/tree/l $d/outside
        \\file link -symbolic $d/tree/fl $d/outside/keep.txt
        \\file link -symbolic $d/tree/sub/up $d/tree
        \\file copy $d/tree $d/copy
        \\file copy $d/tree/l $d/copyl
        \\list [file type $d/copy/l] [expr {{[file readlink $d/copy/l] eq "$d/outside"}}] [file type $d/copy/fl] [file type $d/copy/sub/up] [file type $d/copyl] [llength [glob -directory $d/outside *]]
    , .{dir});
    try std.testing.expectEqualStrings("link 1 link link link 1", try it.str(try it.eval(script)));
}

test "file copy on Windows copies a junction as a junction to the same target, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-copyjunc-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, d: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ d, rest });
        }
    }.p;
    for ([_][]const u8{ "", "outside", "tree", "tree\\sub" }) |rest| {
        const p = if (rest.len == 0) base else try at(a, base, rest);
        if (WinFs.CreateDirectoryW((try WinFs.w(a, p)).ptr, null) == 0) return error.TestUnexpectedResult;
    }
    try WinFs.writeNew(a, try at(a, base, "outside\\keep.txt"), "keep");
    try WinFs.junction(a, try at(a, base, "tree\\j"), try at(a, base, "outside"));
    try WinFs.junction(a, try at(a, base, "tree\\sub\\up"), try at(a, base, "tree"));

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\file copy $d/tree $d/copy
        \\file copy $d/tree/j $d/copyj
        \\set out [list [file type $d/copy/j] [file readlink $d/copy/j] [file type $d/copy/sub/up] [file type $d/copyj] [llength [glob -directory $d/outside *]]]
        \\file delete -force $d/copy $d/copyj $d/tree
        \\lappend out [file exists $d/outside/keep.txt]
    , .{base});
    const want = try std.fmt.allocPrint(a, "link {{{s}\\outside}} link link 1 1", .{base});
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    _ = WinFs.DeleteFileW((try WinFs.w(a, try at(a, base, "outside\\keep.txt"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, base, "outside"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, base)).ptr);
}

/// The names of `%Z` for Dubai, Sao Paulo, Kathmandu, a rule of the
/// script, an offset, and Antarctica/Troll in 1950, with the zone data of
/// the build and the form `names`.
fn zoneNames(names: @import("clock.zig").Names) ![]const u8 {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.clock_host = .{ .now = fixedClock, .zone = buildZone, .names = names };
    const got = try it.str(try it.eval(
        \\set out {}
        \\foreach spec {:Asia/Dubai :America/Sao_Paulo :Asia/Kathmandu <+04>-4 +04} {
        \\    lappend out [clock format 1910347200 -timezone $spec -format %Z]
        \\}
        \\lappend out [clock format -631152000 -timezone :Antarctica/Troll -format %Z]
        \\join $out " "
    ));
    return std.testing.allocator.dupe(u8, got);
}

test "clock gives a numeric zone name with its minutes as tclsh on Windows does" {
    // tclsh 8.6.16 and 9.0.4 on Windows read the zone data of their
    // library: +0400 for Dubai. -00, a rule of the script, and a name
    // with minutes stay.
    const got = try zoneNames(.tcl);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("+0400 -0300 +0545 +04 +04 -00", got);
}

test "clock gives a numeric zone name as the data has it as tclsh on Linux does" {
    // tclsh 8.6.16 on Linux reads the zoneinfo of the system: +04.
    const got = try zoneNames(.data);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("+04 -03 +0545 +04 +04 -00", got);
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

test "fileevent names an event by a unique prefix, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    try std.testing.expectEqualStrings("{set x 1} {} 1 {bad event name \"\": must be readable or writable} {TCL LOOKUP INDEX {event name} {}}", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fileevent $r read {set x 1}
        \\fileevent $w w {}
        \\set out [list [fileevent $r readable] [fileevent $w writable] [catch {fileevent $r {}} m o] $m [dict get $o -errorcode]]
        \\close $r; close $w
        \\set out
    )));
}

test "binary gives the results and the error codes of tclsh 8.6 and 9.1 (ztcl#979)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        const got = try it.str(try it.eval(
            \\proc t {s} {
            \\    set r [catch $s m o]
            \\    if {!$r} {binary scan $m H* m; return $m}
            \\    list $m [dict get $o -errorcode]
            \\}
            \\binary scan [binary format w -2] wu a
            \\list [t {binary format x*}] [t {binary format w 99999999999999999999}] $a \
            \\    [t {binary decode uuencode bogus!}] [t {binary decode uuencode -strict #D5J}] \
            \\    [t {binary decode hex}] [t {binary format f x}] [t {binary encode base64 -maxlen -1 x}]
        ));
        const want = if (ver == .v8_6)
            \\{{cannot use "*" in format string with "x"} NONE} {{integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}} 18446744073709551614 {{invalid uuencode character "b" at position 0} {TCL BINARY DECODE INVALID}} 915aa0 {{wrong # args: should be "binary decode hex ?options? data"} {TCL WRONGARGS}} {{expected floating-point number but got "x"} {TCL VALUE NUMBER}} {{line length out of range} {TCL BINARY ENCODE LINE_LENGTH}}
        else
            \\{{cannot use "*" in format string with "x"} NONE} ffff0f632d5ec76b 18446744073709551614 {{invalid uuencode character "b" (U+000062) at position 0} {TCL BINARY DECODE INVALID}} 915aa0 {{wrong # args: should be "binary decode hex ?options? data"} {TCL WRONGARGS}} {{expected floating-point number but got "x"} {TCL VALUE NUMBER}} {{line length out of range} {TCL BINARY ENCODE LINE_LENGTH}}
        ;
        try std.testing.expectEqualStrings(want, got);
    }
}

test "the word commands read tcl_wordchars and tcl_nonwordchars, as tclsh (ztcl#979)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The lines of tclsh 8.6.16: the default, the form of Windows, and
    // two classes that share characters.
    try std.testing.expectEqualStrings("{1 4 4 8 -1 3} {3 4 4 -1 -1 3} {6 6 0 8 -1 3}", try it.str(try it.eval(
        \\proc all {} {
        \\    list [tcl_endOfWord "a-b c" 0] [tcl_startOfNextWord "a-b c" 2] [tcl_startOfPreviousWord "a-b c d" 5] \
        \\        [tcl_endOfWord "buy milk." 3] [tcl_endOfWord "buy milk" 3] [tcl_wordBreakAfter "a-b c" 2]
        \\}
        \\set r [list [all]]
        \\set tcl_wordchars {\S}; set tcl_nonwordchars {\s}
        \\lappend r [all]
        \\set tcl_nonwordchars {\W}
        \\lappend r [list [tcl_endOfWord "1!a_b-," 0] [tcl_startOfNextWord "1!a_b-," 0] [tcl_startOfPreviousWord "1!a_b-," 3] [tcl_endOfWord "buy milk." 3] [tcl_endOfWord "buy milk" 3] [tcl_wordBreakAfter "a-b c" 2]]
    )));
}

test "the built-in ensembles of Tcl: the code of tkchat in Tcl 8.6 and 9.1" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        // A run that does not use the maps makes none of their commands.
        _ = try it.eval("proc use {d} { dict get $d a }; use {a 1}; namespace ensemble exists dict; namespace ensemble configure string -map");
        try std.testing.expect(!it.ens_made);
        // tkchat 1.600, bin/tkchat_compat86.tcl. `use` was compiled with
        // `dict get` inlined before the change of the map.
        const got = try it.eval(
            \\proc ::tcl::dict::getwithdefault {dict args} {
            \\    if {[dict exists $dict {*}[lrange $args 0 end-1]]} {
            \\        return [dict get $dict {*}[lrange $args 0 end-1]]
            \\    }
            \\    return [lindex $args end]
            \\}
            \\namespace ensemble configure ::dict -map [dict merge \
            \\    [namespace ensemble configure ::dict -map] \
            \\    [dict create getwithdefault ::tcl::dict::getwithdefault]]
            \\list [use {a 2}] [dict getwithdefault {a 1} b 5] [dict getw {a 1} a 0] \
            \\    [namespace ensemble exists dict] [::tcl::dict::get {a 3} a] \
            \\    [lsort [info commands ::tcl::dict::getw*]] [catch {dict bogus} m] [string match "*getwithdefault, incr*" $m]
        );
        try std.testing.expectEqualStrings("2 5 1 1 3 ::tcl::dict::getwithdefault 1 1", try it.str(got));
        try std.testing.expect(it.ens_made);
    }
}

test "the built-in ensembles of Tcl: errors, prefixes, -unknown, and a hidden base" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        // The texts of tclsh 8.6: a direct call names its own command,
        // and a call through a new word of the map names that word.
        const got = try it.eval(
            \\catch {::tcl::dict::get} a
            \\namespace ensemble configure dict -map [dict merge [namespace ensemble configure dict -map] {gg ::tcl::dict::get}]
            \\catch {dict gg} b
            \\set c [dict ex {a 1} a]
            \\namespace ensemble configure dict -unknown {apply {{e s args} {return [list ::tcl::dict::get]}}}
            \\list $a $b $c [catch {dict nosuch {a 5} a} m]:$m
        );
        try std.testing.expectEqualStrings(
            "{wrong # args: should be \"::tcl::dict::get dictionary ?key ...?\"} {wrong # args: should be \"dict gg dictionary ?key ...?\"} 1 0:5",
            try it.str(got),
        );
        // A hidden base takes the commands of its map with it, so a
        // hidden `file` leaves no way to its subcommands.
        const hid = try it.eval(
            \\interp hide {} dict
            \\set r [list [catch {::tcl::dict::get {a 1} a} m] $m]
            \\interp expose {} dict
            \\lappend r [::tcl::dict::get {a 1} a]
        );
        try std.testing.expectEqualStrings("1 {invalid command name \"::tcl::dict::get\"} 1", try it.str(hid));
    }
}

test "the built-in ensembles of Tcl: a base hidden before the first use, renamed, or replaced" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        const got = try it.eval(
            \\interp hide {} dict
            \\set r [catch {::tcl::dict::get {a 1} a}]
            \\interp expose {} dict
            \\lappend r [::tcl::dict::get {a 1} a]
            \\rename string s2
            \\interp hide {} s2
            \\lappend r [catch {::tcl::string::length abc}]
            \\interp expose {} s2
            \\rename s2 string
            \\lappend r [::tcl::string::length abc]
            \\rename dict d
            \\proc dict args {}
            \\interp hide {} dict
            \\lappend r [::tcl::dict::get {a 1} a]
        );
        try std.testing.expectEqualStrings("1 1 1 3 1", try it.str(got));
    }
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

test "channels: line buffering writes a line that ends in cr, and keeps a part line after a full buffer (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    // The results come from tclsh 8.6.16 (io-4.2 and io-2.4).
    const got = try it.str(try it.eval(
        \\proc sink {cmd c args} {
        \\    switch $cmd {
        \\        initialize {return {initialize finalize watch write}}
        \\        write {append ::out [lindex $args 0]; return [string length [lindex $args 0]]}
        \\    }
        \\}
        \\set r {}
        \\set ::out ""
        \\set c [chan create write sink]
        \\fconfigure $c -buffering line -translation cr
        \\puts $c abcde
        \\lappend r $::out
        \\close $c
        \\set ::out ""
        \\set c [chan create write sink]
        \\fconfigure $c -buffering line -translation lf -buffersize 16
        \\puts -nonewline $c "abcdefg\nhijklmnopqrstuvwxyz"
        \\lappend r $::out
        \\close $c
        \\string map [list \r <CR> \n <LF>] $r
    ));
    try std.testing.expectEqualStrings("{abcde<CR>} {abcdefg<LF>hijklmno}", got);
}

test "channels: a transform calls limit?, clear on a write, and drain and flush at a close (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    // The calls come from tclsh 8.6.16 (iortrans-6.1, 7.1, and 2.19).
    const got = try it.str(try it.eval(
        \\proc src {cmd c args} {
        \\    switch $cmd {
        \\        initialize {return {initialize finalize watch read write}}
        \\        read {set n [lindex $args 0]; set d [string range $::data 0 [expr {$n-1}]]; set ::data [string range $::data $n end]; return $d}
        \\        write {return [string length [lindex $args 0]]}
        \\    }
        \\}
        \\proc xf {cmd h args} {
        \\    if {$cmd eq "initialize"} {return {initialize finalize limit? clear drain flush read write}}
        \\    lappend ::log $cmd
        \\    switch $cmd { limit? {return 4} read {return [lindex $args 0]} write {return [lindex $args 0]} }
        \\}
        \\set ::data "abcdefghij"
        \\set ::log {}
        \\set c [chan push [chan create {read write} src] xf]
        \\set r [read $c 6]
        \\puts -nonewline $c x; flush $c
        \\close $c
        \\list $r $::log
    ));
    try std.testing.expectEqualStrings("abcdef {limit? read limit? read clear write drain flush finalize}", got);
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

test "trace: enterstep and leavestep traces run for each command of a call, and history follows tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // `history` comes with the capability `package`.
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // The lines come from tclsh 8.6.16 (trace-21.5, 34.1, history-6.15).
    const got = try it.str(try it.eval(
        \\proc foo {a} {set b $a}
        \\set log {}
        \\proc t {args} {lappend ::log $args}
        \\trace add execution foo {enter leave enterstep leavestep} t
        \\foo 3
        \\trace remove execution foo {enter leave enterstep leavestep} t
        \\proc bar {} {lappend ::x bar}
        \\proc once {args} {lappend ::x $args; trace remove execution bar enterstep once}
        \\trace add execution bar enterstep once
        \\bar
        \\history clear
        \\history add {set q 1}
        \\history add {set q 2}
        \\list $log $::x [history event -1] [catch {history keep -3} m] $m [history info 1]
    ));
    try std.testing.expectEqualStrings(
        "{{{foo 3} enter} {{set b 3} enterstep} {{set b 3} 0 3 leavestep} {{foo 3} 0 3 leave}} {{{lappend ::x bar} enterstep} bar} {set q 1} 1 {illegal keep count \"-3\"} {     2  set q 2}",
        got,
    );
}

test "vars: uplevel levels, return -options, upvar, unset --, and array set follow tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The results come from tclsh 8.6.16 (uplevel-4.x, cmdMZ-return-2.14,
    // upvar-8.4, set-old-7.14, set-old-8.35, var-10.1).
    const got = try it.str(try it.eval(
        \\set r {}
        \\lappend r [catch {uplevel {set y 1}} m] $m
        \\lappend r [apply {{} {uplevel -0xffffffff {set q 1}}}] [catch {apply {{} {uplevel 0.2 {}}}} m] $m
        \\lappend r [catch {return -level 0 -code error -options {-code foo -options {-code break}}}]
        \\lappend r [catch {apply {{} {upvar 0 b b}}} m] $m
        \\set -- abc
        \\lappend r [catch {unset --}] [info exists --] [catch {unset -- --}] [info exists --]
        \\set a 44
        \\lappend r [catch {array set a {k v}} m] $m [catch {array set arr(x) {}} m] $m
    ));
    try std.testing.expectEqualStrings(
        "1 {bad level \"1\"} 1 1 {bad level \"0.2\"} 3 1 {can't upvar from variable to itself} 0 1 0 0 1 {can't set \"a(k)\": variable isn't array} 1 {can't set \"arr(x)\": variable isn't array}",
        got,
    );
}

test "trace: a trace on an element makes the array, and unset runs the traces of each element (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The results come from tclsh 8.6.16 (trace-12.1, 12.8, 4.4, 4.6).
    const got = try it.str(try it.eval(
        \\set r {}
        \\proc t {args} {lappend ::r $args}
        \\trace add variable x(0) write t
        \\lappend r [catch {set x 22} m] $m
        \\set y 44
        \\lappend r [catch {trace add variable y(0) write t} m] $m
        \\set z(0) 18
        \\trace add variable z(1) unset t
        \\unset -nocomplain z(1)
        \\set w(1) 18
        \\trace add variable w(1) unset t
        \\unset w
        \\set r
    ));
    try std.testing.expectEqualStrings(
        "1 {can't set \"x\": variable is array} 1 {can't trace \"y(0)\": variable isn't array} {z 1 unset} {w 1 unset}",
        got,
    );
}

test "trace: an unset of an array runs its own traces, then each traced element in the order of its traces (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The order of tclsh 8.6.16 for x: the array, then a, b, and c.
    const got = try it.str(try it.eval(
        \\set r {}
        \\proc t {args} {lappend ::r $args}
        \\foreach e {a b c} {set x($e) 1; trace add variable x($e) unset t}
        \\trace add variable x unset t
        \\unset x
        \\set r
    ));
    try std.testing.expectEqualStrings("{x {} unset} {x a unset} {x b unset} {x c unset}", got);
}

test "set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)" {
    // The results of tclsh 8.6.16 and 9.1.0. The procs compile at the
    // first call, so each splice runs the op `lsplice`.
    try check(&.{
        .{ "proc K {x y} {set x}; proc f {} { set l {a b c d e}; for {set i 0} {$i < 5} {incr i} { set j [expr {4 - $i}]; set a [lindex $l $j]; set l [lreplace [K $l [set l {}]] $j $j [string toupper $a]] }; set l }; f", "A B C D E" },
        .{ "proc K {x y} {set x}; proc f {} { set l {}; foreach x {1 2 3 4 5 6 7 8 9 10 11 12} { set l [linsert [K $l [set l {}]] 0 $x] }; set l }; f", "12 11 10 9 8 7 6 5 4 3 2 1" },
        .{ "proc f {} { set l {a b c d e f}; set l [lreplace $l 1 3]; set l [lreplace $l end end]; set l [linsert $l end y z]; set l [linsert $l end-1 q]; set l }; f", "a e y q z" },
        .{ "proc f {} { set l {a b c}; set m $l; set l [lreplace $l 0 0 X]; list $l $m }; f", "{X b c} {a b c}" },
        .{ "proc K {x y} {set x}; proc f {} { set l {a b c}; set r [set l [lreplace [K $l [set l {}]] 1 1 Y]]; lappend l Z; list $r $l }; f", "{a Y c} {a Y c Z}" },
        .{ "proc f {} { set l {a b c}; set l [lreplace $l 1 1 [lindex $l 0] [llength $l]]; set l }; f", "a a 3 c" },
        .{ "proc K {x y} {set x}; proc f {} { set l {a b c}; catch {set l [lreplace [K $l [set l {}]] 0 0 $nosuch]}; list [info exists l] $l }; f", "1 {}" },
        .{ "proc K {x y} {set x}; proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 $nosuch] }; catch f m o; dict get $o -errorinfo", "can't read \"nosuch\": no such variable\n    while executing\n\"lreplace [K $l [set l {}]] 0 0 $nosuch\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"" },
        .{ "proc f {} { set l {a b c}; set l [lreplace $l x 0 Q] }; catch f m o; dict get $o -errorinfo", "bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?\n    while executing\n\"lreplace $l x 0 Q\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"" },
        .{ "proc K {x y} {set x}; proc f {} { set l {a b c}; catch {set l [lreplace [K $l [set l {}]] bad 0]}; set l }; f", "" },
        .{ "proc f {} { set l \"a \\{b\"; set l [lreplace $l 0 0 x] }; catch f m o; dict get $o -errorinfo", "unmatched open brace in list\n    while executing\n\"lreplace $l 0 0 x\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"" },
        .{ "proc f {} { set l [lreplace $nolist 0 0 x] }; catch f m o; dict get $o -errorinfo", "can't read \"nolist\": no such variable\n    while executing\n\"lreplace $nolist 0 0 x\"\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"" },
        .{ "proc f {} { set l {1 2 3}; set l [lreplace $l 10 12 x]; set l [lreplace $l -5 -1 y]; set l [linsert $l -3 z]; set l [linsert $l 99 w]; set l }; f", "z y 1 2 3 x w" },
        .{ "proc f {} { set d {a 1 b 2}; dict get $d a; set d [lreplace $d 0 0 c]; list [dict get $d c] [catch {dict get $d a}] }; f", "1 1" },
        .{ "proc K {x y} {set x}; proc f {} { set l {a b}; set l [lreplace [K $l [set l {}]] 0 0]; set l [lreplace [K $l [set l {}]] 0 0]; set l [linsert [K $l [set l {}]] 0 n]; set l }; f", "n" },
        .{ "proc f {} { global G; set G {x y}; set G [lreplace $G 0 0 X]; set G }; f", "X y" },
        .{ "proc K {x y} {return $y}; proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }; f", "X" },
        .{ "proc K {x y} {return -level 0 $x}; proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }; f", "X b c" },
        .{ "proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }; catch f m; set m", "invalid command name \"K\"" },
    });
}

test "package: vsatisfies pads a stable bound with a0, prefer stays latest, and a:::b names a::b (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // The results come from tclsh 8.6.16 (package-11.x, 15.4, init-3.0).
    const got = try it.str(try it.eval(
        \\set r {}
        \\foreach {v req} {5.0a0 5.0 8.5b1 8.5- 3.0a1 2 8.5b1 8.5-8.5 8.5 8.5a0-8.5.0} {
        \\    lappend r [package vsatisfies $v $req]
        \\}
        \\lappend r [package prefer latest] [package prefer stable]
        \\namespace eval a {proc b {} {return ok}}
        \\lappend r [a:::b] [namespace which a:::b]
        \\set auto_index(foo:::bar::blah) {namespace eval foo {namespace eval bar {proc blah {} {return 1}}}}
        \\lappend r [foo:::bar::blah]
    ));
    try std.testing.expectEqualStrings("1 1 0 0 0 latest latest ok ::a::b 1", got);
}

test "a list read of text keeps the text as the string form of the list (#284)" {
    // The results of tclsh 8.6.16; tclsh 9.1.0 gives the same, but for
    // the message of the `{5}` case. Each proc compiles at the first
    // call, so the reads run the op `list_shimmer`.
    try check(&.{
        .{ "proc f {} { set l \"a  b\"; llength $l; return $l }; f", "a  b" },
        .{ "proc f {} { set s {set ::r1 [list a b]; set ::r2 c}; llength $s; eval $s; list $::r1 $::r2 $s }; f", "{a b} c {set ::r1 [list a b]; set ::r2 c}" },
        .{ "proc f {} { set s {set ::u1 x; set ::u2 y}; lindex $s 0; uplevel #0 $s; list $::u1 $::u2 }; f", "x y" },
        .{ "proc f {} { set x {{5}}; llength $x; list [catch {expr {$x + 1}} m] $m }; f", "1 {can't use non-numeric string as operand of \"+\"}" },
        .{ "proc f {} { set x \"   \"; llength $x; list [string length $x] [expr {$x eq \"\"}] }; f", "3 0" },
        .{ "proc f {} { set d {a 1 b 2 a 3}; set v [dict get $d a]; list $v $d [dict size $d] }; f", "3 {a 1 b 2 a 3} 2" },
        .{ "proc f {} { set l {x  y z}; lindex $l end; lappend l w; list $l [llength $l] }; f", "{x y z w} 4" },
        .{ "proc f {} { set l {x  y z}; llength $l; lset l 1 Q; set l }; f", "x Q z" },
        .{ "proc f {} { set l {p q  r s}; lindex $l end-1; list [lindex $l end] [lindex $l end-3] [lindex $l end-4] [lindex $l 1+1] [lrange $l 1 end] $l }; f", "s p {} r {q r s} {p q  r s}" },
        .{ "proc f {} { set l {a b c}; llength $l; set m $l; lappend m d; list $l $m }; f", "{a b c} {a b c d}" },
        .{ "proc f {} { set l \"a {b c} d\"; dict exists $l a; list [lindex $l 1] $l }; f", "{b c} {a {b c} d}" },
        .{ "proc f {} { set l {a b c}; llength $l; foreach v $l { append o $v }; list $o $l }; f", "abc {a b c}" },
        .{ "proc f {} { set l \"a b\\t c\"; llength $l; string length $l }; f", "6" },
        .{ "proc f {} { set ::g \"k1 v1 k2 v2\"; upvar #0 g gg; dict get $gg k2; list $::g [dict get $::g k1] }; f", "{k1 v1 k2 v2} v1" },
        .{ "proc f {} { set l \"a \\{b\"; llength $l }; f", "!unmatched open brace in list" },
        .{ "proc f {} { set l {1 2 3}; llength $l; expr {[lindex $l 0] + [lindex $l end]} }; f", "4" },
    });
}
