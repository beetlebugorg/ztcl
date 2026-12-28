//! Tests of variables: links, element traces that make an array, `unset`,
//! `append`, and `upvar`.
//!
//! trace_tests.zig has the traces.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const evalStr = testkit.evalStr;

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

test "trace add variable on a missing element stops the searches of its array (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // set-old-9.10 and 9.11 of Tcl.
    const got = try it.str(try it.eval(
        \\set a(a) 1
        \\set x [array startsearch a]
        \\trace add var a(b) read {}
        \\set r [list [catch {array next a $x} m] $m]
        \\set b(a) 1
        \\set y [array startsearch b]
        \\trace add var b(a) read {}
        \\lappend r [array nextelement b $y]
    ));
    try std.testing.expectEqualStrings("1 {couldn't find search \"s-1-a\"} a", got);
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
        // `global` outside a proc does nothing (Tcl_GlobalObjCmd of
        // tclVar.c): gx is a variable of the namespace.
        .{ "namespace eval e {global gx; set gx 5}; list [set e::gx] [info exists ::gx]", "5 0" },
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

test "the errorCode of a set of an element of a scalar follows tclsh 8.6.16 (#244)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.str(try it.eval(
        \\set r {}
        \\set z 1
        \\lappend r [catch {set z(1) 9} m] $m $::errorCode
        \\proc p {} {set z 1; set z(1) 9}
        \\lappend r [catch {p} m] $m $::errorCode
        \\set x 0
        \\proc q {} {upvar 1 x arr; set arr(k) 9}
        \\lappend r [catch {q} m] $m $::errorCode
    ));
    try std.testing.expectEqualStrings(
        "1 {can't set \"z(1)\": variable isn't array} {TCL LOOKUP VARNAME z} 1 {can't set \"z(1)\": variable isn't array} {TCL LOOKUP VARNAME} 1 {can't set \"arr(k)\": variable isn't array} {TCL LOOKUP VARNAME}",
        got,
    );
}

test "a name with three leading colons is the global variable without the first colon" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    _ = try it.eval("set :::v 1");
    try std.testing.expectEqualStrings("1", try evalStr(&it, "info exists v"));
    try std.testing.expectEqualStrings("0", try evalStr(&it, "info exists :v"));
    _ = try it.eval("proc p {} { global :w; set :w 2 }; p");
    try std.testing.expectEqualStrings("0", try evalStr(&it, "info exists w"));
    try std.testing.expectEqualStrings("2", try evalStr(&it, "proc r {} {global :w; set :w}; r"));
    _ = try it.eval("proc q {} {global {}}; q");
}

test "a link to a variable of a deleted namespace or array fails a write, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\namespace eval a { variable foo 2 }
        \\upvar 0 a::foo foo
        \\namespace delete a
        \\proc p {} { array set x {0 1}; upvar 0 x(0) y; unset x; list [catch {set y 1} m] $m }
        \\proc q {} { upvar nosuch y; info vars }
        \\set k [namespace eval n { variable r 1; namespace delete [namespace current]; set r }]
        \\list [catch {set foo 3} m] $m [p] [q] $k
    );
    try std.testing.expectEqualStrings("1 {can't set \"foo\": upvar refers to variable in deleted namespace} {1 {can't set \"y\": upvar refers to element in deleted array}} y 1", try it.str(got));
}

test "an unset traced variable leaves no entry, unless its trace set it again" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set warm 1; trace add variable warm write list; unset warm");
    const before = it.global.vars.items.len;
    _ = try it.eval(
        \\for {set i 0} {$i < 200} {incr i} {
        \\    set ::t$i 1
        \\    trace add variable ::t$i {write unset} list
        \\    unset ::t$i
        \\}
        \\unset i
    );
    try std.testing.expectEqual(before, it.global.vars.items.len);
    const again = try it.eval(
        \\proc back args {set ::x 5}
        \\set x 1; trace add variable x unset back; unset x
        \\proc link {} {upvar #0 z l; trace add variable ::z write list; unset ::z; set l 9; set ::z}
        \\set z 1; list $x [link]
    );
    try std.testing.expectEqualStrings("5 9", try it.str(again));
}

test "a write trace that unsets its own variable, and sets it again, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\set x 1; trace add variable x write {apply {args {unset ::x; for {set i 0} {$i < 9} {incr i} {set ::n$i v}}}}
        \\lappend r [set x 2] [info exists x] [set x 3] [trace info variable x]
        \\set y 1; trace add variable y write {apply {args {unset ::y; set ::y 7}}}
        \\lappend r [set y 2] $y
        \\proc t args {unset ::z; set ::z 8; trace add variable ::z write u}
        \\proc u args {lappend ::log $args}
        \\set z 1; trace add variable z write t
        \\lappend r [set z 2] [set z 5] $log
    );
    try std.testing.expectEqualStrings("{} 0 3 {} 7 7 8 5 {{z {} write}}", try it.str(got));
}

test "an unset global variable leaves no entry, unless a link or a declaration names it (ztcl#2460)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval ::t {}; set ::t::warm 1; unset ::t::warm");
    const before = it.global.vars.items.len;
    // A new name each time: scalars, arrays, and names in the global
    // namespace, from the top level and from a proc.
    _ = try it.eval(
        \\proc mk {i} { set ::t::p$i 1; unset ::t::p$i }
        \\for {set i 0} {$i < 300} {incr i} {
        \\    set ::t::s$i 1; unset ::t::s$i
        \\    set ::t::a${i}(x) 1; unset ::t::a$i
        \\    set g$i 1; unset g$i
        \\    mk $i
        \\}
    );
    try std.testing.expect(it.global.vars.items.len <= before + 3);
    // The rest of the names stay found after the removals move entries.
    try std.testing.expectEqualStrings("4950 100", try it.str(try it.eval(
        \\for {set i 0} {$i < 100} {incr i} { set ::t::k$i $i }
        \\for {set i 0} {$i < 100} {incr i 2} { unset ::t::k$i }
        \\set s 0
        \\for {set i 1} {$i < 100} {incr i 2} { incr s [set ::t::k$i] }
        \\for {set i 0} {$i < 100} {incr i 2} { set ::t::k$i $i; incr s $i }
        \\list $s [llength [info vars ::t::k*]]
    )));
    // A link keeps the variable: a set through it after the unset makes
    // the same variable again.
    try std.testing.expectEqualStrings("2 2 1 0 1", try it.str(try it.eval(
        \\proc up {} { upvar #0 ::t::u x; set x 1; unset ::t::u; set x 2; set ::t::u }
        \\proc gl {} { global gv; set gv 2 }
        \\set gv 1; unset gv; set r [list [up] [gl]]
        \\namespace eval ::t { variable d }
        \\set ::t::d 1; unset ::t::d
        \\namespace eval ::t { variable d 1 }
        \\lappend r $::t::d
        \\proc ex {} { upvar #0 ::t::e y; unset ::t::e; info exists y }
        \\set ::t::e 1; lappend r [ex]
        \\coroutine co apply {{} { upvar #0 ::t::c v; yield; set v 1 }}
        \\set ::t::c 0; unset ::t::c; co; lappend r $::t::c
    )));
}

test "an unset through a link, and of an array with a link to an element, leaves no entry (ztcl#2627)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval(
        \\proc up {n} { upvar #0 $n d; set d(x) 1; unset d }
        \\proc gl {n} { global $n; set ${n}(x) 1; unset $n }
        \\proc sc {n} { upvar #0 $n d; set d 1; unset d }
        \\proc el {n} { upvar #0 ${n}(x) e; set e 1; unset ::$n }
        \\proc en {n} { upvar #0 ${n}(x) e; set e 1 }
        \\namespace eval ::t { variable declared }
        \\up w1; gl w2; sc w3; el w4; en w5; unset w5
    );
    const before = it.global.vars.items.len;
    // Each kind leaves up to half of the entries until the next sweep.
    _ = try it.eval(
        \\foreach p {up gl sc el} { for {set i 0} {$i < 400} {incr i} { $p ::t::$p$i } }
        \\for {set i 0} {$i < 400} {incr i} { en ::t::en$i; unset ::t::en$i }
    );
    try std.testing.expect(it.global.vars.items.len < before + 2 * 128);
    // A link that lives keeps its variable through a sweep, and so does a
    // declaration.
    try std.testing.expectEqualStrings("7 7 1 {} 0", try it.str(try it.eval(
        \\proc live {} {
        \\    upvar #0 ::t::kept k ::t::arr(x) e
        \\    set k 1; set e 1; unset k
        \\    for {set i 0} {$i < 2000} {incr i} { up ::t::z$i }
        \\    set k 7; set e 7
        \\    list [set ::t::kept] [set ::t::arr(x)]
        \\}
        \\list {*}[live] [llength [info vars ::t::declared]] [info vars ::t::z*] [info exists ::t::declared]
    )));
}

test "an unset of a traced array kills the links to its elements (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // trace-16.6 of Tcl.
    const got = try it.str(try it.eval(
        \\proc tr {args} { upvar 1 y x y(0) e; lappend ::info [catch {unset x} m] $m [catch {set e xyzzy} m] $m }
        \\set y(0) 1234; set info {}
        \\trace add variable y(0) read tr
        \\lappend info [catch {set y(0)} m] $m
    ));
    try std.testing.expectEqualStrings("0 {} 1 {can't set \"e\": upvar refers to element in deleted array} 1 {can't read \"y(0)\": no such variable}", got);
}

test "append: a write trace runs once for each value (ztcl#2490)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        .{ "set ::log {}; set l {}; trace add variable l write {apply {args {lappend ::log $::l}}}; append l a b c; set ::log", "a ab abc" },
        .{ "proc p {} {set ::log {}; set l x; trace add variable l write {apply {args {upvar 1 l v; lappend ::log $v}}}; append l 1 2; set ::log}; p", "x1 x12" },
        .{ "set ::log {}; array set a {}; trace add variable a write {apply {args {lappend ::log $::a(k)}}}; append a(k) p q; set ::log", "p pq" },
        .{ "set m {}; append m a b c", "abc" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "read and unset of a variable that `variable` declared: found, as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A variable with no value that `variable` declared is found: a read is
    // TCL READ VARNAME, and an unset is TCL UNSET VARNAME and removes it.
    // One that a `set` then `unset` left behind is not found: a lookup.
    // The output of tclsh 8.6.16 for the same script.
    const got = try it.str(try it.eval(
        \\proc ec {script} {
        \\    set c [catch {uplevel 1 $script} m o]
        \\    list $c [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : {}}] $m
        \\}
        \\list \
        \\  [ec {namespace eval n {variable v}; set n::v}] \
        \\  [ec {unset n::v}] \
        \\  [info vars n::*] \
        \\  [ec {set n::v}] \
        \\  [ec {set n::v 1; unset n::v; set n::v}] \
        \\  [ec {variable gv; unset gv}] \
        \\  [info vars gv] \
        \\  [ec {set gv}]
    ));
    try std.testing.expectEqualStrings(
        \\{1 {TCL READ VARNAME} {can't read "n::v": no such variable}} {1 {TCL UNSET VARNAME} {can't unset "n::v": no such variable}} {} {1 {TCL LOOKUP VARNAME n::v} {can't read "n::v": no such variable}} {1 {TCL LOOKUP VARNAME n::v} {can't read "n::v": no such variable}} {1 {TCL UNSET VARNAME} {can't unset "gv": no such variable}} {} {1 {TCL LOOKUP VARNAME gv} {can't read "gv": no such variable}}
    , got);
}

test "an unset takes the mark of `variable` away, under each name of the variable" {
    // The output of tclsh 8.6 and 9.1 for the same script.
    for (@as([2]@FieldType(tcl.Interp, "tcl"), .{ .v8_6, .v9_1 })) |level| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(level);
        const got = try it.str(try it.eval(
            \\namespace eval n {}
            \\set r {}
            \\namespace eval n {variable b; set b 1}; unset ::n::b; lappend r [info vars ::n::*]
            \\proc p {} {variable ::n::c; set c 1; unset c; info vars ::n::*}; lappend r [p] [info vars ::n::*]
            \\proc p {} {variable ::n::c; array set c {x 1}; unset ::n::c; info vars ::n::*}; lappend r [p]
            \\proc q {} {unset ::n::c}
            \\proc p {} {variable ::n::c; set c 1; q; info vars ::n::*}; lappend r [p]
            \\proc p {} {variable ::n::f; info vars ::n::*}; lappend r [p] [info vars ::n::*]
            \\proc p {} {variable ::n::f; unset -nocomplain f; info vars ::n::*}; lappend r [p] [info vars ::n::*]
            \\namespace eval n {variable g; upvar 0 g h; set h 1; unset h}; lappend r [info vars ::n::*]
            \\lappend r [catch {unset ::n::g} m] $m
        ));
        try std.testing.expectEqualStrings("{} {} {} {} {} ::n::f ::n::f {} {} ::n::h 1 {can't unset \"::n::g\": no such variable}", got);
    }
}

test "a variable that a proc declares, sets, and unsets leaves no entry" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // As http::geturl and http::cleanup do with the state of each request.
    _ = try it.eval(
        \\namespace eval ::h {}
        \\proc get {t} { variable $t; upvar 0 $t state; array set state {a 1 b 2} }
        \\proc gone {t} { variable $t; upvar 0 $t state; if {[info exists state]} {unset state} }
        \\get ::h::0; gone ::h::0
    );
    const before = it.global.vars.items.len;
    _ = try it.eval("for {set i 0} {$i < 2000} {incr i} { get ::h::$i; gone ::h::$i }");
    try std.testing.expect(it.global.vars.items.len < before + 256);
    try std.testing.expectEqual(0, it.declared.count());
}
