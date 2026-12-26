//! Tests of `trace`, and of the commands that run the traces of a
//! variable or of a command. Each script runs at the levels Tcl 8.6 and
//! Tcl 9.1, in the interpreter and with the JIT at threshold 0. The
//! results come from tclsh 8.6.14 and tclsh 9.1.0. A result that starts
//! with "!" is an error message.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testing = std.testing;

fn run(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |v| return it.str(v) else |e| switch (e) {
        error.TclError => return std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)}),
        else => return e,
    }
}

fn checkAt(v: tcl.interp.TclVersion, script: []const u8, want: []const u8) !void {
    for ([_]bool{ false, true }) |jit| {
        var it: tcl.Interp = undefined;
        try it.init(testing.allocator);
        defer it.deinit();
        it.disableJit();
        if (jit and !it.enableJit(.{ .threshold = 0 })) continue;
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        try it.setTclVersion(v);
        const got = try run(&it, script);
        if (!std.mem.eql(u8, got, want)) {
            std.debug.print("Tcl {s}, JIT {}: {s}\nwant: {s}\ngot:  {s}\n", .{ v.version(), jit, script, want, got });
            return error.TestUnexpectedResult;
        }
    }
}

/// Runs each script of `cases` at both levels, which give one result.
fn check(cases: []const [2][]const u8) !void {
    for (cases) |c| {
        try checkAt(.v8_6, c[0], c[1]);
        try checkAt(.v9_1, c[0], c[1]);
    }
}

test "info exists runs the read traces of the variable (ztcl#2599)" {
    try check(&.{
        // A read trace makes the variable, in a proc and at the top level.
        .{ "proc p {} {trace add variable v read {apply {args {upvar 1 v v; set v 1}}}; info exists v}; p", "1" },
        .{ "trace add variable v read {set ::v 1;#}; info exists v", "1" },
        // An element that is not there, and a link to an element.
        .{ "array set a {x 1}; trace add variable a(y) read {set ::a(y) 5;#}; list [info exists a(y)] [info exists a(x)]", "1 1" },
        .{ "array set a {x 1}; trace add variable a(y) read {set ::a(y) 5;#}; proc p {} {upvar #0 a(y) z; info exists z}; p", "1" },
        // The trace deletes the variable, its trace, or both.
        .{ "set v 1; trace add variable v read {unset -nocomplain ::v;#}; proc p {} {global v; info exists v}; list [p] [info exists v]", "0 0" },
        .{ "proc t args {trace remove variable ::v read t; unset ::v}; set v 1; trace add variable v read t; list [info exists v] [info exists v]", "0 0" },
        .{ "set v(1) 1; trace add variable v read {unset -nocomplain ::v;#}; info exists v(1)", "0" },
        // An error of the trace is dropped, and an array has no array trace.
        .{ "set v 1; trace add variable v read {error x;#}; list [info exists v] [info exists v]", "1 1" },
        .{ "set r {}; set a(x) 1; trace add variable a array {lappend ::r}; list [info exists a] $r", "1 {}" },
    });
}

test "a write trace that removes itself changes the result of the write (ztcl#2599)" {
    const start = "proc t args {trace remove variable ::v write t; set ::v T}; set v 0; trace add variable v write t; proc p {} {global v; ";
    try check(&.{
        .{ start ++ "set v 2}; p", "T" },
        .{ start ++ "}; set v 2", "T" },
        .{ start ++ "incr v}; p", "T" },
        .{ start ++ "append v 2 3}; p", "T3" },
        .{ start ++ "lappend v 2}; p", "T" },
        // The trace unsets the variable too.
        .{ "proc t args {trace remove variable ::v write t; unset ::v}; set v 0; trace add variable v write t; list [set v 2] [info exists v]", "{} 0" },
    });
}

test "lset and the dict commands give the value after the write traces (ztcl#2599)" {
    const start = "set d {a 1}; trace add variable d write {set ::d {q r};#}; ";
    try check(&.{
        .{ start ++ "lset d 0 9", "q r" },
        .{ start ++ "dict set d a 2", "q r" },
        .{ start ++ "dict unset d a", "q r" },
        .{ start ++ "dict incr d a", "q r" },
        .{ start ++ "dict append d a 2", "q r" },
        .{ start ++ "dict lappend d a 2", "q r" },
        .{ start ++ "proc p {} {global d; dict set d a 2; dict set d a 3}; p", "q r" },
        // The trace unsets the variable.
        .{ "set d {a 1}; trace add variable d write {unset ::d;#}; list [dict set d a 2] [info exists d]", "{} 0" },
        .{ "set d {a 1}; trace add variable d write {unset ::d;#}; list [lset d 0 2] [info exists d]", "{} 0" },
    });
    try checkAt(.v9_1, start ++ "ledit d 0 0 z", "q r");
}

test "the end of a proc runs the unset traces of elements and of variables with no value (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; ";
    try check(&.{
        .{ start ++ "proc p {} {set a(1) x; trace add variable a(1) unset log; return}; p; set r", "{a 1 unset}" },
        .{ start ++ "proc p {} {trace add variable v unset log; return}; p; set r", "{v {} unset}" },
        // The traces of the array run before those of the element.
        .{ start ++ "proc p {} {set a(1) x; trace add variable a unset {log w}; trace add variable a(1) unset log; return}; p; set r", "{w a {} unset} {a 1 unset}" },
        // A trace that fails, and one that deletes the proc, stop no other.
        .{ start ++ "proc p x {trace add variable x unset {error e;#}; trace add variable x unset log; set y(1) 1; trace add variable y(1) unset {rename p {};#}; return 5}; list [p 1] $r [info commands p]", "5 {{x {} unset}} {}" },
        .{ start ++ "proc p {} {trace add variable v {read write} log; return 1}; list [p] [p] $r", "1 1 {}" },
    });
}

test "a trace with an empty command runs no script (ztcl#2599)" {
    try check(&.{
        .{ "set g 1; trace add variable g {read write unset} {}; list [set g] [set g 2] [trace info variable g] [unset g]", "1 2 {{{read write unset} {}}} {}" },
        .{ "set g(1) 1; trace add variable g array [list]; array size g", "1" },
        .{ "set r {}; proc {} args {lappend ::r $args}; proc f {} {}; trace add command f {rename delete} {}; rename f g; rename g {}; set r", "" },
    });
}

test "each code of a variable trace but ok is an error of the read or the write (ztcl#2599)" {
    const code = " m o] $m [dict get $o -errorcode]";
    try check(&.{
        .{ "set v 0; trace add variable v write {return -code break X;#}; list [catch {set v 1}" ++ code, "1 {can't set \"v\": X} {TCL WRITE VARNAME}" },
        .{ "set v 0; trace add variable v write {return X;#}; list [catch {set v 1}" ++ code, "1 {can't set \"v\": X} {TCL WRITE VARNAME}" },
        .{ "set v 0; trace add variable v read {continue;#}; proc p {} {global v; foreach x 1 {set v}}; list [catch {p}" ++ code, "1 {can't read \"v\": } {TCL READ VARNAME}" },
        .{ "set v(1) 0; trace add variable v array {return -code 7 x;#}; list [catch {array size v}" ++ code, "1 {can't trace array \"v\": x} NONE" },
        .{ "set v(1) 0; trace add variable v array {error x;#}; catch {array size v}; set errorInfo", "x\n    while executing\n\"error x\"\n    (array trace on \"v\")\n    invoked from within\n\"array size v\"" },
        .{ "set v 1; trace add variable v write {break;#}; catch {set v 2}; set errorInfo", "\n    (write trace on \"v\")\n    invoked from within\n\"set v 2\"" },
        // An unset trace that fails stops no unset and no other trace.
        .{ "set r {}; set v 0; trace add variable v unset {lappend ::r}; trace add variable v unset {return -code 7 x;#}; list [catch {unset v} m] $m $r", "0 {} {v {} unset}" },
        .{ "set v 1; trace add variable v write {error q w {A B};#}; try {set v 2} trap {TCL WRITE} m {set m}", "can't set \"v\": q" },
        // The unset trace of a local keeps the code that the proc returns.
        .{ "proc p {} {set v 1; trace add variable v unset {apply {args {return -code 9 no}}}; return -code break -level 2 yes}; proc q {} {p; return no}; list [catch q m] $m", "3 yes" },
    });
}

test "a trace runs while another trace of its command or variable runs (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; proc p x {return $x}; ";
    try check(&.{
        // The other enter trace runs for the call in the first one.
        .{ start ++ "proc t args {if {[incr ::n] < 3} {p b}}; trace add execution p enter log; trace add execution p enter t; p a; set r", "{{p b} enter} {{p a} enter}" },
        // Two traces with the same words are two traces.
        .{ start ++ "trace add execution p leave {log 1}; trace add execution p leave {log 1}; p a; llength $r", "2" },
        // A trace removes one that waits, and adds one with the same words.
        .{ start ++ "proc t args {trace remove execution p enter log; trace add execution p enter log}; trace add execution p enter log; trace add execution p enter t; p a; set r", "" },
        .{ start ++ "set v 1; proc t args {trace remove variable ::v write log; trace add variable ::v write log}; trace add variable v write log; trace add variable v write t; set v 2; set r", "" },
        // A trace that deletes the command stops the traces after it.
        .{ start ++ "proc t args {rename p {}}; trace add execution p leave log; trace add execution p leave t; p a; set r", "{{p a} 0 a leave}" },
        .{ start ++ "proc t args {rename p {}}; trace add execution p leave t; trace add execution p leave log; p a; set r", "" },
        // The same for a rename trace: a removed one does not run.
        .{ start ++ "proc t args {trace remove command q rename log}; trace add command p rename log; trace add command p rename t; rename p q; set r", "" },
        // A delete in a rename trace runs the delete traces.
        .{ start ++ "proc t args {rename q {}}; trace add command p delete log; trace add command p rename t; rename p q; list $r [info commands {[pq]}]", "{{::q {} delete}} {}" },
        // A rename in a rename trace runs no trace.
        .{ start ++ "proc t args {log $args; rename q z}; trace add command p rename t; rename p q; list $r [info commands {[pqz]}]", "{{{::p ::q rename}}} z" },
    });
}

test "an execution trace gives its return code to the caller of the command (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; proc p x {log body $x; return $x}; ";
    const loop = "foreach x {1 2} {log $x; p $x; log no}; set r";
    try check(&.{
        // The command, or the rest of the loop, does not run.
        .{ start ++ "trace add execution p enter {continue;#}; " ++ loop, "1 2" },
        .{ start ++ "trace add execution p enter {break;#}; " ++ loop, "1" },
        .{ start ++ "trace add execution p leave {continue;#}; " ++ loop, "1 {body 1} 2 {body 2}" },
        .{ start ++ "trace add execution p enter {return -code 9 X;#}; list [catch {p a} m o] $m [dict get $o -code] $r", "2 X 9 {}" },
        .{ start ++ "trace add execution p leave {apply {args {return -code 9 X}}}; list [catch {p a} m] $m $r", "9 X {{body a}}" },
        // An error of the script keeps its code and its error trace.
        .{ start ++ "trace add execution p enter {error a b {C D};#}; list [catch {p a} m] $m $::errorCode $::errorInfo", "1 a {C D} {b\n    (enter trace on \"p a\")}" },
        .{ start ++ "trace add execution p leave {error a b {C D};#}; list [catch {p a} m] $m $::errorCode $::errorInfo", "1 a {C D} {b\n    (leave trace on \"p a\")}" },
        .{ "proc f {} {set z 1; return ok}; trace add execution f leavestep {error a b {C D};#}; list [catch f m] $m $::errorCode $::errorInfo", "1 a {C D} {b\n    (leave trace on \"set z 1\")\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"}" },
        // The error and the return options of the command stay after a trace.
        .{ "proc f {} {error no no {N O}}; trace add execution f leave {catch {error q};#}; list [catch f m] $m $::errorCode $::errorInfo", "1 no {N O} {no\n    (procedure \"f\" line 1)\n    invoked from within\n\"f\"}" },
        .{ "proc f {} {return -opt x ok}; trace add execution f leave {catch {return -opt y q};#}; list [catch f m o] $m [dict get $o -opt] [dict get $o -code]", "0 ok x 0" },
        // The second leave trace gets the result of the script of the first.
        .{ start ++ "trace add execution p leave {return -level 0 T;#}; trace add execution p leave log; list [p a] $r", "a {{body a} {{p a} 0 T leave}}" },
    });
}

test "an enter trace that deletes or replaces the command (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; proc p x {log body; return $x}; trace add execution p leave log; ";
    try check(&.{
        .{ start ++ "trace add execution p enter {rename p {};#}; list [catch {p a} m] $m $::errorCode $r", "1 {invalid command name \"p\"} {TCL LOOKUP COMMAND p} {}" },
        .{ start ++ "proc t args {proc p x {log new; return 7}; trace add execution p {enter leave} log}; trace add execution p enter t; list [p a] $r", "7 {new {{p a} 0 7 leave}}" },
        .{ start ++ "proc p x {rename p q; return $x}; trace add execution p leave log; p a; set r", "{{p a} 0 a leave}" },
        .{ start ++ "proc p x {rename p {}; return $x}; trace add execution p leave log; p a; set r", "" },
        .{ "namespace eval n {proc p {} {return 1}}; set r {}; trace add execution n::p enter {namespace delete n;#}; trace add execution n::p leave {lappend r}; list [catch n::p m] $m $r", "1 {invalid command name \"n::p\"} {}" },
    });
}

test "a tail call runs after the leave traces of its proc (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; proc q {} {log q; return Q}; proc p {} {tailcall q}; ";
    const oo = "oo::class create C {method k {} {my m}; method m {} {tailcall q}}; C create o; ";
    try check(&.{
        .{ start ++ "trace add execution p leave log; list [p] $r", "Q {{p 0 {} leave} q}" },
        .{ start ++ "trace add execution p leave log; trace add execution q {enter leave} log; list [p] $r", "Q {{p 0 {} leave} {q enter} q {q 0 Q leave}}" },
        // The step traces of p do not watch the body of q.
        .{ start ++ "trace add execution p {enterstep leavestep} log; list [p] $r", "Q {{{tailcall q} enterstep} {{tailcall q} 2 {} leavestep} q}" },
        .{ start ++ "interp alias {} al {} p; trace add execution al leave log; list [al] $r", "Q {{al 0 {} leave} q}" },
        .{ start ++ "namespace eval e {namespace export p; proc p {} {tailcall ::q}; namespace ensemble create}; trace add execution e leave log; list [e p] $r", "Q {{{e p} 0 {} leave} q}" },
        .{ start ++ oo ++ "trace add execution o leave log; list [o k] $r", "Q {q {{o k} 0 Q leave}}" },
        .{ start ++ "trace add execution apply leave log; list [apply {{} {tailcall q}}] $r", "Q {{{apply {{} {tailcall q}}} 0 {} leave} q}" },
        // A long chain of tail calls uses no stack, and an error of the
        // trace drops the tail call.
        .{ "proc p n {if {$n > 0} {tailcall p [incr n -1]}; return done}; set c 0; trace add execution p leave {incr ::c;#}; list [p 5000] $c", "done 5001" },
        .{ start ++ "trace add execution p leave {error e;#}; list [catch p m] $m $r", "1 e {}" },
        // The trace deletes the proc or the target.
        .{ start ++ "trace add execution p leave {rename p {};#}; list [p] $r", "Q q" },
        .{ start ++ "trace add execution p leave {rename q {};#}; list [catch p m] $m $r", "1 {invalid command name \"q\"} {}" },
        // A trace around a yield.
        .{ start ++ "proc p {} {yield 1; tailcall q}; proc g {} {p}; trace add execution p leave log; coroutine c g; trace add execution c leave log; list [c] $r", "Q {{p 0 {} leave} q}" },
    });
}

test "step traces see the target of an alias and the command of a built-in ensemble (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; ";
    const add = "trace add execution p {enterstep leavestep} log; list [p] $r";
    try check(&.{
        .{ start ++ "interp alias {} al {} set z 1; proc p {} {al}; " ++ add, "1 {{al enterstep} {{set z 1} enterstep} {{set z 1} 0 1 leavestep} {al 0 1 leavestep}}" },
        .{ start ++ "proc p {} {string length abc}; " ++ add, "3 {{{string length abc} enterstep} {{::tcl::string::length abc} enterstep} {{::tcl::string::length abc} 0 3 leavestep} {{string length abc} 0 3 leavestep}}" },
        .{ start ++ "proc p {} {info lev 0}; " ++ add, "p {{{info lev 0} enterstep} {{::tcl::info::level 0} enterstep} {{::tcl::info::level 0} 0 p leavestep} {{info lev 0} 0 p leavestep}}" },
        .{ start ++ "proc p {} {catch {string foo}}; trace add execution p enterstep log; p; set r", "{{catch {string foo}} enterstep} {{string foo} enterstep}" },
        // A step trace deletes the command that it watches, or the proc.
        .{ start ++ "proc q {} {return Q}; proc p {} {catch q m; return $m}; trace add execution p enterstep {apply {{c args} {if {$c eq {q}} {rename q {}}}}}; p", "invalid command name \"q\"" },
        .{ start ++ "proc p {} {set a 1; set b 2}; trace add execution p enterstep {catch {rename p {}};#}; list [p] [info commands p]", "2 {}" },
        .{ start ++ "proc p {} {set a 1; set b 2}; proc t args {log $args; trace remove execution p enterstep t}; trace add execution p enterstep t; list [p] $r", "2 {{{{set a 1} enterstep}}}" },
    });
}

test "info exists of a link to an element runs the traces of the element only (ztcl#2599)" {
    try check(&.{.{ "set n 0; set a(d) 1; trace add variable a read {incr ::n;#}; trace add variable a(d) read {incr ::n 10;#}; proc p {} {upvar #0 a(d) d; info exists d}; list [p] $n", "1 10" }});
}

test "a link to an element runs the traces of the array at level 9.1 only (ztcl#2599)" {
    const script = "set r {}; proc log args {lappend ::r $args}; set a(d) 1; trace add variable a {read write unset} log; trace add variable a(d) write log; proc p {} {upvar #0 a(d) d; set d 4; incr d; unset d}; p; set r";
    try checkAt(.v8_6, script, "{d {} write} {d {} write}");
    try checkAt(.v9_1, script, "{d d write} {d d write} {d d read} {d d write} {d d write} {d d unset}");
}

test "upvar to a name of a namespace makes a variable of the namespace (ztcl#2599)" {
    const code = " m o] $m [dict get $o -errorcode]";
    try check(&.{
        .{ "set x 1; proc p {} {upvar 0 ::x ::y; set ::y 5}; p; list $x $y", "5 5" },
        .{ "set x 1; upvar 0 x ::y; set y 5; list $x [info vars ::y]", "5 ::y" },
        .{ "array set a {1 x}; proc p {} {upvar 0 ::a ::u; upvar 0 ::a(1) ::w}; p; list $u(1) $w", "x x" },
        .{ "namespace eval n {variable x 7}; proc p {} {upvar 0 ::n::x n::y}; p; set n::y", "7" },
        // A name with a namespace counts from the frame of the level.
        .{ "namespace eval n::k {variable v 1}; namespace eval n {proc p {} {::q}}; proc q {} {upvar 1 k::v z; set z}; n::p", "1" },
        .{ "proc p {} {set z 1; upvar 0 z ::u}; list [catch p" ++ code, "1 {bad variable name \"::u\": can't create namespace variable that refers to procedure variable} {TCL UPVAR INVERTED}" },
        .{ "proc p {} {set z(1) 1; upvar 0 z(1) ::u}; list [catch p" ++ code, "1 {bad variable name \"::u\": can't create namespace variable that refers to procedure variable} {TCL UPVAR INVERTED}" },
        .{ "proc p {} {set z 1; q}; proc q {} {upvar 1 z y; upvar 0 y ::u}; list [catch p" ++ code, "1 {bad variable name \"::u\": can't create namespace variable that refers to procedure variable} {TCL UPVAR INVERTED}" },
        .{ "set x 1; list [catch {upvar 0 x ::x}" ++ code, "1 {can't upvar from variable to itself} {TCL UPVAR SELF}" },
        .{ "set x 1; set u 2; proc p {} {upvar 0 ::x ::u}; list [catch p" ++ code, "1 {variable \"::u\" already exists} {TCL UPVAR EXISTS}" },
        .{ "set x 1; trace add variable u read x; proc p {} {upvar 0 ::x ::u}; list [catch p" ++ code, "1 {variable \"::u\" has traces: can't use for upvar} {TCL UPVAR TRACED}" },
        .{ "set x 1; list [catch {upvar 0 x nosuch::y}" ++ code, "1 {can't create \"nosuch::y\": parent namespace doesn't exist} {TCL LOOKUP VARNAME nosuch::y}" },
        .{ "set v 1; list [catch {upvar 0 v(1) z}" ++ code, "1 {can't access \"v(1)\": variable isn't array} {TCL LOOKUP VARNAME v}" },
    });
}

test "a trace or a link of a variable in a missing namespace is an error (ztcl#2599)" {
    const code = " m o] $m [dict get $o -errorcode]";
    const want = "parent namespace doesn't exist} {TCL LOOKUP VARNAME no::v}";
    try check(&.{
        .{ "list [catch {trace add variable no::v read x}" ++ code, "1 {can't trace \"no::v\": " ++ want },
        .{ "list [catch {trace add variable no::v(1) read x}" ++ code, "1 {can't trace \"no::v(1)\": " ++ want },
        .{ "list [catch {upvar #0 no::v y}" ++ code, "1 {can't access \"no::v\": " ++ want },
        .{ "namespace eval n {}; list [catch {namespace upvar n no::v y}" ++ code, "1 {can't access \"no::v\": " ++ want },
        .{ "namespace eval n::k {}; namespace upvar n k::v y; set y 1; trace add variable n::k::v read x; info vars n::k::*", "::n::k::v" },
        .{ "trace info variable no::v; trace remove variable no::v read x", "" },
    });
}

test "const of a variable with a value is an error (ztcl#2599)" {
    const want = "1 {can't make constant \"y\": variable already exists} {TCL LOOKUP CONST} 1";
    try checkAt(.v9_1, "set y 1; list [catch {const y 3} m o] $m [dict get $o -errorcode] $y", want);
    try checkAt(.v9_1, "proc p y {list [catch {const y 3} m o] $m [dict get $o -errorcode] $y}; p 1", want);
    try checkAt(.v9_1, "set y 1; proc p {} {global y; list [catch {const y 3} m o] $m [dict get $o -errorcode] $y}; p", want);
    try checkAt(.v9_1, "set y 1; trace add variable y write {set ::r 1;#}; list [catch {const y 3} m o] $m [dict get $o -errorcode] $y", want);
    try checkAt(.v9_1, "trace add variable y write {set ::r 1;#}; const y 3; const y 4; list $y $r", "3 1");
    try checkAt(.v9_1, "proc p {} {for {set i 0} {$i < 2} {incr i} {const c 5}; return $c}; p", "5");
}

test "the delete traces of a command run while the command is there (ztcl#2599)" {
    const start = "set r {}; proc c {} {return OLD}; proc t args {lappend ::r [catch {c} m] $m";
    const add = "}; trace add command c delete t; ";
    try check(&.{
        .{ start ++ add ++ "rename c {}; list $r [info commands c]", "{0 OLD} {}" },
        .{ start ++ add ++ "proc c {} {return NEW}; list $r [c]", "{0 OLD} NEW" },
        .{ start ++ "; rename c {}; lappend ::r [info commands c]" ++ add ++ "rename c {}; list $r [info commands c]", "{0 OLD {}} {}" },
        .{ start ++ "; proc c {} {return NEW}" ++ add ++ "rename c {}; list $r [c]", "{0 OLD} NEW" },
        .{ start ++ "; rename c d; lappend ::r [d]" ++ add ++ "rename c {}; list $r [info commands {[cd]}]", "{0 OLD OLD} {}" },
        .{ "set r {}; interp alias {} c {} set x 1; trace add command c delete {lappend r [c];#}; rename c {}; list $r $x [info commands c]", "1 1 {}" },
        .{ "set r {}; interp create k; trace add command k delete {lappend r [k eval {set x 1}];#}; rename k {}; list $r [interp children]", "1 {}" },
        .{ "set r {}; interp create k; trace add command k delete {interp delete k;#}; rename k {}; interp children", "" },
        .{ "namespace eval n {proc c {} {}}; trace add command n::c delete {namespace delete n;#}; rename n::c {}; list [namespace exists n] [info commands n::*]", "0 {}" },
        // In a rename trace, the command has its new name.
        .{ "set r {}; proc c {} {}; trace add command c delete {lappend r}; trace add command c rename {rename c {};#}; rename c d; list $r [info commands {[cd]}]", "{::d {} delete} {}" },
        // An imported command has traces of its own.
        .{ "set r {}; namespace eval n {namespace export c; proc c {} {return N}}; namespace import n::c; trace add command c delete {lappend r [c];#}; rename c {}; list $r [n::c] [info commands c]", "N N {}" },
        .{ "set r {}; proc c {} {}; trace add command c delete {error x;#}; rename c {}; info commands c", "" },
    });
}

test "the error codes of traces, nesting, imports, and ensembles (ztcl#2599)" {
    const code = " m o; list $m [dict get $o -errorcode]";
    try check(&.{
        .{ "set v(1) 1; catch {set v 2}" ++ code, "{can't set \"v\": variable is array} {TCL WRITE VARNAME}" },
        .{ "set v(1) 1; catch {variable v 2}" ++ code, "{can't set \"v\": variable is array} {TCL WRITE VARNAME}" },
        .{ "set v(1) 1; trace add variable v write x; catch {set v 2}" ++ code, "{can't set \"v\": variable is array} {TCL WRITE VARNAME}" },
        .{ "proc p {} p; catch p" ++ code, "{too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}" },
        .{ "catch {namespace import {n o::a}}" ++ code, "{unknown namespace in import pattern \"n o::a\"} {TCL LOOKUP NAMESPACE {n o::a}}" },
        .{ "catch {namespace import a}" ++ code, "{no namespace specified in import pattern \"a\"} {TCL IMPORT ORIGIN}" },
        .{ "catch {namespace import {}}" ++ code, "{empty import pattern} {TCL IMPORT EMPTY}" },
        .{ "proc x {} {}; namespace eval n {namespace export x; proc x {} {}}; catch {namespace import n::x}" ++ code, "{can't import command \"x\": already exists} {TCL IMPORT OVERWRITE}" },
        .{ "namespace eval a {namespace export *; proc p {} {}}; namespace eval b {namespace export *; namespace import ::a::p}; catch {namespace eval a {namespace import -force ::b::p}}" ++ code, "{import pattern \"::b::p\" would create a loop containing command \"::a::p\"} {TCL IMPORT LOOP}" },
        .{ "catch {namespace import ::a}" ++ code, "{import pattern \"::a\" tries to import from namespace \"\" into itself} {TCL IMPORT SELF}" },
        .{ "catch {namespace forget no::a}" ++ code, "{unknown namespace in namespace forget pattern \"no::a\"} {TCL LOOKUP NAMESPACE no::a}" },
        .{ "catch {namespace export a::b}" ++ code, "{invalid export pattern \"a::b\": pattern can't specify a namespace} {TCL EXPORT INVALID}" },
        .{ "catch {namespace ensemble create -command e -map {a {}}}" ++ code, "{ensemble subcommand implementations must be non-empty lists} {TCL ENSEMBLE EMPTY_TARGET}" },
        .{ "catch {namespace ensemble create -command e -map a}" ++ code, "{missing value to go with key} {TCL VALUE DICTIONARY}" },
        .{ "catch {trace info nosuch}" ++ code, "{bad option \"nosuch\": must be execution, command, or variable} {TCL LOOKUP INDEX option nosuch}" },
        .{ "catch {proc cb {a b c} {}; trace add command puts bogus cb}" ++ code, "{bad operation \"bogus\": must be delete or rename} {TCL LOOKUP INDEX operation bogus}" },
        .{ "catch {proc cb {n e op} {}; trace add variable v bogus cb}" ++ code, "{bad operation \"bogus\": must be array, read, unset, or write} {TCL LOOKUP INDEX operation bogus}" },
        .{ "catch {set a 1; trace add variable a(1) write {apply {args {}}}}" ++ code, "{can't trace \"a(1)\": variable isn't array} {TCL LOOKUP VARNAME a}" },
        .{ "catch {coroutine c lsort -command {apply {{a b} yield}} {1 2}}" ++ code, "{cannot yield: C stack busy} {TCL COROUTINE CANT_YIELD}" },
    });
}

test "a read trace that fails gives incr, lappend, and dict no value (ztcl#2599)" {
    const start = "set v {k 1}; set a(x) 1; trace add variable v read {error e;#}; trace add variable a read {error e;#}; proc q s {catch $s m; return $m}; ";
    try check(&.{
        .{ start ++ "list [q {incr ::v}] [q {incr ::a(x) 4}]", "1 4" },
        .{ start ++ "list [q {dict set ::v k 4}] [q {dict incr ::v z}] [q {dict append ::v z 6}] [q {dict lappend ::v z 6}] [q {dict unset ::v k}]", "{k 4} {z 1} {z 6} {z 6} {}" },
        .{ start ++ "list [lappend v 6 7] [lappend a(x) 6 7] [lappend v]", "{6 7} {6 7} {}" },
        .{ start ++ "proc p {} {global v; incr v; incr v}; p", "1" },
        .{ start ++ "list [q {lset ::v 0 1}] [q {set ::a(x)}]", "{can't read \"::v\": e} {can't read \"::a(x)\": e}" },
    });
}

test "lappend of one value in a proc runs no read trace (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; proc p {} {global a v; trace add variable a {read write} log; trace add variable v {read write} log; set i 5; ";
    try check(&.{
        .{ start ++ "lappend a(x) 1; lappend a($i) 1; lappend v 1}; p; set r", "{a x write} {a 5 write} {v {} write}" },
        .{ start ++ "lappend a(x) 1 2; lappend v 1 2}; p; set r", "{a x read} {a x write} {v {} read} {v {} write}" },
        .{ "set r {}; proc log args {lappend ::r $args}; set v 1; trace add variable v read log; proc p {} {global v; catch {lappend v 1}}; p; p; p; set r", "" },
    });
}

test "a coroutine cannot yield in the script of a trace (ztcl#2599)" {
    const start = "proc t args {lappend ::r [catch {yield Y} m o] $m [dict get $o -errorcode]}; set r {}; set v 1; ";
    const busy = "1 {cannot yield: C stack busy} {TCL COROUTINE CANT_YIELD}";
    try check(&.{
        .{ start ++ "trace add variable v {read write unset} t; coroutine A apply {{} {set ::v 2; set ::v; unset ::v; return}}; set r", busy ++ " " ++ busy ++ " " ++ busy },
        .{ start ++ "proc c {} {set z 1}; trace add execution c {enter leave enterstep leavestep} t; coroutine A c; set r", busy ++ " " ++ busy ++ " " ++ busy ++ " " ++ busy },
        .{ start ++ "proc c {} {}; trace add command c {rename delete} t; coroutine A apply {{} {rename c d; rename d {}}}; set r", busy ++ " " ++ busy },
        .{ "proc t {n i op} {if {$::phase} {lappend ::r $i} elseif {$i eq {x}} {yield Y} elseif {$i eq {y}} {A}}; set phase 0; set r {}; array set a {x 0 y 0 z 0}; trace add variable a write t; catch {coroutine A apply {{} {set ::a(x) 1}}} m; lappend r $m [catch {set a(y) 2}]; set phase 1; set a(x) 5; set a(z) 6; set r", "{can't set \"::a(x)\": cannot yield: C stack busy} 1 x z" },
        // A `yieldto` that fails leaves no command for the next yield.
        .{ "proc t args {catch {yieldto lappend ::r bad}}; set r {}; set v 1; trace add variable v write t; lappend r [coroutine A apply {{} {set ::v 2; yield y1; return e}}] [A]; set r", "y1 e" },
        // A coroutine that starts and ends in the script can yield.
        .{ "proc t args {lappend ::r [coroutine B apply {{} {set x [yield 1]; lappend ::r $x; yield 2; return 3}}] [B q] [B] [info commands B]}; set r {}; set v 1; trace add variable v write t; coroutine A apply {{} {set ::v 2; yield; set ::v 3}}; A; set r", "q 1 2 3 {} q 1 2 3 {}" },
        .{ "proc t args {lappend ::r [catch B m] $m}; set r {}; coroutine B apply {{} {yield 1; yield 2; return 3}}; set v 1; trace add variable v write t; coroutine A apply {{} {set ::v 2; yield x; set ::v 4}}; A; set r", "0 2 0 3" },
    });
}

test "the step traces of a command end at its delete (ztcl#2599)" {
    try check(&.{
        .{ "set r {}; proc log args {lappend ::r $args}; proc c {} {set a 1; rename c {}; set b 2}; trace add execution c {enterstep leavestep} log; list [c] $r", "2 {{{set a 1} enterstep} {{set a 1} 0 1 leavestep} {{rename c {}} enterstep}}" },
        .{ "set r {}; proc log args {lappend ::r $args}; proc c {} {rename c d; set b 2}; trace add execution c leavestep log; list [c] $r", "2 {{{rename c d} 0 {} leavestep} {{set b 2} 0 2 leavestep}}" },
    });
}

test "no leavestep trace runs for a command that its call deletes (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r [lindex $args 0]}; proc c {} {d; return}; trace add execution c leavestep log; ";
    try check(&.{
        .{ start ++ "proc d {} {rename d {}; list 5}; c; set r", "{rename d {}} {list 5} return" },
        .{ start ++ "proc d {} {rename d {}; proc d {} {}}; c; set r", "{rename d {}} {proc d {} {}} return" },
        .{ start ++ "proc d {} {rename d e; list 5}; c; set r", "{rename d e} {list 5} d return" },
    });
}

test "a link to an element makes its array (ztcl#2599)" {
    try check(&.{
        .{ "proc p {} {upvar 0 a(x) v; list [array exists a] [array size a] [catch {set a 3} m] $m [catch {set a(y)} m] $m [incr v] [array get a]}; p", "1 0 1 {can't set \"a\": variable is array} 1 {can't read \"a(y)\": no such element in array} 1 {x 1}" },
        .{ "upvar 0 a(x) v; list [info exists a] [catch {array set a {1 2}}] [info exists v]", "1 0 0" },
        .{ "trace add variable a read {}; upvar 0 a(x) v; list [info exists a] [array exists a] [set v 2] [array get a]", "1 1 2 {x 2}" },
    });
}

test "array runs the array traces of an element with no value (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; trace add variable a(x) array log; trace add variable b array log; ";
    try check(&.{
        .{ start ++ "trace add variable a array log; array size a(y); array size a(x); catch {array set a(x) {}}; set r", "{a x array} {a x array} {a x array} {a x array}" },
        .{ start ++ "array exists a(x); array names a(y); array size b(x); set a(x) 1; array exists a(x); set r", "{a x array}" },
        .{ "trace add variable a(x) array {error e;#}; list [catch {array get a(x)} m] $m", "1 {can't trace array \"a(x)\": e}" },
        .{ "trace add variable a(x) array {unset a;#}; list [catch {array set a(x) {1 2}} m] $m", "1 {can't set \"a(x)\": variable isn't array}" },
    });
}

test "lappend with {*} in a proc runs the read traces as with the items (ztcl#2599)" {
    const start = "set n 0; set w 1; trace add variable w read {incr ::n;#}; proc p {} {global w; set l {1 2}; ";
    try check(&.{
        .{ start ++ "lappend w {*}{1 2}; lappend w {*}$l; lappend w {*}[list 1]; lappend w {*}{}}; p; p; set n", "8" },
        .{ start ++ "lappend w {*}{1}}; p; p; set n", "0" },
    });
}

test "array set of a scalar in a proc names the variable (ztcl#2599)" {
    try check(&.{
        .{ "proc p {} {set v 1; set n v; list [catch {array set v {x 1}} m o] $m [dict get $o -errorcode] [catch {array set $n {x 1}} m] $m}; p", "1 {can't array set \"v\": variable isn't array} {TCL WRITE ARRAY} 1 {can't set \"v(x)\": variable isn't array}" },
        .{ "list [catch {array set b(x) {1 2}}] [array exists b]", "1 1" },
    });
}

test "a trace of an element that unsets another element keeps the value (ztcl#2599)" {
    const start = "set a(y) 5; set a(x) 1; trace add variable a(x) {read write} {unset -nocomplain a(y);#}; ";
    try check(&.{
        .{ start ++ "list [set a(x)] [set a(x) 2]", "1 2" },
        .{ start ++ "set a(y) 5; list [lappend a(x) 3] [array get a]", "{1 3} {x {1 3}}" },
    });
}

test "a trace that unsets its element and sets it again gives the new value (ztcl#2599)" {
    const start = "proc t args {unset ::a(x); set ::a(x) new}; set a(x) 1; ";
    try check(&.{
        .{ start ++ "trace add variable a(x) {read write} t; list [set a(x)] [catch {trace info variable a(x)} m] $m", "new 0 {}" },
        .{ start ++ "trace add variable a {read write} t; list [set a(x)] [set a(x) 2] [append a(x) 2] [lappend a(x) 2] [info exists a(x)]", "new new new new 1" },
        .{ "proc t args {unset ::a; set ::a(x) new}; set a(x) 1; trace add variable a(x) write t; list [set a(x) 2] [set a(x)]", "{} new" },
    });
}

test "array unset with a pattern runs the unset traces of each element (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; array set k {x 1 y 2 xx 3}; ";
    try check(&.{
        .{ start ++ "trace add variable k unset {log k}; trace add variable k(x) unset {log kx}; array unset k x; array unset k q; list $r [trace info variable k(x)] [lsort [array names k]]", "{{k k x unset} {kx k x unset}} {} {xx y}" },
        .{ start ++ "trace add variable k(x) read log; array unset k x*; list $r [trace info variable k(x)] [array get k]", "{} {} {y 2}" },
        .{ start ++ "trace add variable k(x) unset {set ::k(x) 5; error e;#}; array unset k x*; lsort [array get k]", "2 5 x y" },
    });
}

test "the cost of array unset with an unset trace does not grow with the square of the array (ztcl#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc t args {incr ::n}; set l {}; for {set i 0} {$i < 2000} {incr i} {lappend l $i $i}; array set k $l; trace add variable k unset t");
    it.compute_limit = 400_000;
    // The elements that stay keep their order.
    try std.testing.expectEqualStrings("1111 0 20 21 22", try @import("testkit.zig").eval(&it, "array unset k 1*; list $n {*}[lrange [array names k] 0 0] {*}[lrange [array names k] 9 11]"));
    it.compute_limit = 1 << 40;
}

test "a trace that deletes the array ends an array unset (ztcl#2599)" {
    // tclsh ends with a panic in this case.
    try check(&.{
        .{ "array set k {x 1 y 2}; trace add variable k(x) unset {unset ::k;#}; array unset k *; array exists k", "0" },
    });
}

test "the unset traces of an array run for a missing element with a trace or a link (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; ";
    try check(&.{
        .{ start ++ "set a(z) 1; trace add variable a unset log; trace add variable a(y) read log; unset -nocomplain a(y); unset -nocomplain a(y); set r", "{a y unset}" },
        .{ start ++ "trace add variable a unset log; trace add variable a(y) unset log; set a(z) 1; unset -nocomplain a(y); unset a; set r", "{a y unset} {a y unset} {a {} unset}" },
        .{ start ++ "trace add variable a unset log; set a(z) 1; upvar 0 a(y) v; unset -nocomplain a(y); unset -nocomplain a(x); set r", "{a y unset}" },
        .{ start ++ "trace add variable a unset log; proc u args {unset -nocomplain ::a(y)}; trace add variable a read u; set a(z) 1; catch {set a(y)}; set r", "{::a y unset}" },
        .{ start ++ "proc w args {set ::a(x) 1}; trace add variable a unset w; trace add variable a write log; upvar 0 a(x) v; catch {unset a(x)}; set r", "{::a x write}" },
    });
}

test "a trace of an array can add a trace of the element for the same event (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; ";
    try check(&.{
        .{ start ++ "proc add args {trace add variable ::a(x) write log}; trace add variable a write add; set a(x) 1; set r", "{a x write}" },
        .{ start ++ "proc add args {trace remove variable ::a(x) write {log 2}}; trace add variable a(x) write {log 2}; trace add variable a write add; set a(x) 1; set r", "" },
    });
}

test "dict runs no read trace of an array that is not there (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; trace add variable a read log; ";
    try check(&.{
        .{ start ++ "dict set a(x) k 1; dict set a(y) k 1; set r", "{a y read}" },
        .{ start ++ "dict incr a(x) k; set r", "" },
    });
}

test "incr of an element with a read trace makes the array first (ztcl#2599)" {
    try check(&.{
        .{ "proc t args {lappend ::r [array exists ::a]}; trace add variable a read t; incr a(x); set r", "1" },
        .{ "set r {}; set a 1; trace add variable a read {lappend r;#}; list [catch {incr a(x)} m] $m [catch {lappend a(x) 1} m] $m $r", "1 {can't read \"a(x)\": variable isn't array} 1 {can't set \"a(x)\": variable isn't array} {}" },
    });
}

test "an error of a trace names the link to the element (ztcl#2599)" {
    try check(&.{
        .{ "upvar 0 a(x) v; trace add variable v write {error e;#}; list [catch {set v 1} m] $m [catch {append v 1} m] $m [catch {set a(x) 1} m] $m", "1 {can't set \"v\": e} 1 {can't set \"v\": e} 1 {can't set \"a(x)\": e}" },
        .{ "upvar 0 a(x) v; trace add variable v {read array} {error e;#}; list [catch {array size v} m] $m [set v 1] [catch {set v} m] $m [catch {set a(x)} m] $m", "1 {can't trace array \"v\": e} 1 1 {can't read \"v\": e} 1 {can't read \"a(x)\": e}" },
        .{ "set a 1; list [catch {incr a(x)} m] $m", "1 {can't read \"a(x)\": variable isn't array}" },
    });
}

test "a delete trace finds only the older traces of its command (ztcl#2599)" {
    const start = "set r {}; proc log args {lappend ::r $args}; proc c {} {lappend ::r in}; ";
    try check(&.{
        .{ start ++ "trace add execution c enter {log 1}; trace add execution c leave {log 2}; trace add command c delete {log [trace info execution c]; c;#}; trace add execution c leave {log 3}; trace add execution c enterstep {log 4}; rename c {}; set r", "{{{leave {log 2}} {enter {log 1}}}} {1 c enter} in" },
        .{ start ++ "trace add command c delete {log A [llength [trace info command c]] [trace info execution c];#}; trace add execution c leave log; trace add command c delete {log B [llength [trace info command c]] [trace info execution c];#}; rename c {}; set r", "{B 2 {{leave log}}} {A 1 {}}" },
    });
}

test "a link to an element of a deleted array has no value for info exists (ztcl#2599)" {
    try check(&.{
        .{ "set a(x) 1; upvar 0 a(x) v; unset a; set a(x) z; list [info exists v] [catch {set v}]", "0 1" },
        .{ "upvar 0 a(x) v; unset a; trace add variable a(x) read {error e;#}; set a(x) z; info exists v", "0" },
        .{ "array set a {x 1}; upvar 0 a(x) l; trace add variable a(x) read {unset ::a; array set ::a {x 2};#}; list [info exists l] [info exists l]", "0 0" },
    });
}

test "trace: an execution trace on ::tcl::string::equal runs for string equal (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // trace-39.1 of Tcl 9.1: a proc that calls the subcommand counts too.
    const got = try it.str(try it.eval(
        \\proc dotrace args {incr ::n}
        \\proc foo {} {string equal zip zap}
        \\set n 0
        \\foo
        \\trace add execution ::tcl::string::equal enter dotrace
        \\set r [list [string equal a b] $n [::tcl::string::equal a a] $n]
        \\foo
        \\lappend r $n
        \\trace remove execution ::tcl::string::equal enter dotrace
        \\foo
        \\lappend r $n [string length abc]
    ));
    try std.testing.expectEqualStrings("0 1 1 2 3 3 3", got);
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

test "the error trace of an enter trace names the trace script" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("bar\n    while executing\n\"error bar\"\n    (enter trace on \"foo 1\")|INNER {error bar}", try it.str(try it.eval(
        \\proc foo args {}
        \\trace add execution foo enter {error bar;#}
        \\catch {foo 1} m d
        \\return "[dict get $d -errorinfo]|[dict get $d -errorstack]"
    )));
}

test "a delete trace finds its command by name unless its namespace runs (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // trace-34.4 and 34.5 of Tcl.
    const got = try it.str(try it.eval(
        \\proc callback {old - -} { lappend ::x [namespace which -command $old] }
        \\namespace eval ::foo {proc bar {} {}}
        \\trace add command ::foo::bar delete callback
        \\namespace delete ::foo
        \\namespace eval ::foo {proc bar {} {}}
        \\trace add command ::foo::bar delete callback
        \\namespace eval ::foo namespace delete ::foo
        \\set ::x
    ));
    try std.testing.expectEqualStrings("::foo::bar {}", got);
}

test "trace info gives the command as text (#2647)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A C program gets a string object, not the list of the script.
    for ([_][]const u8{
        "trace add variable v read [list a {b c}]; lindex [trace info variable v] 0 1",
        "proc p {} {}; trace add execution p enter [list a {b c}]; lindex [trace info execution p] 0 1",
        "trace add command p delete [list a {b c}]; lindex [trace info command p] 0 1",
    }) |s| {
        const v = try it.eval(s);
        try std.testing.expect(v == .str);
        try std.testing.expectEqualStrings("a {b c}", v.str);
    }
}

test "a bad operation of trace keeps the word in the error code (tclsh 8.6)" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try testing.expectEqualStrings("{bad operation \"bogusop\": must be array, read, unset, or write} {TCL LOOKUP INDEX operation bogusop}", try run(&it, "catch {trace add variable ::x bogusop foo} m o\nlist $m [dict get $o -errorcode]"));
    try testing.expectEqualStrings("{bad operation \"bogusop\": must be delete or rename} {TCL LOOKUP INDEX operation bogusop}", try run(&it, "catch {trace add command foo bogusop bar} m o\nlist $m [dict get $o -errorcode]"));
    try testing.expectEqualStrings("{bad operation \"bogusop\": must be enter, leave, enterstep, or leavestep} {TCL LOOKUP INDEX operation bogusop}", try run(&it, "catch {trace add execution foo bogusop bar} m o\nlist $m [dict get $o -errorcode]"));
}
