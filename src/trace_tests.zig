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
