//! Tests of objects of `oo::` and coroutines.
//!
//! The scripts with no host part are in tests/unit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const check = testkit.check;
const evalStr = testkit.evalStr;
const expectCase = testkit.expectCase;
const scrubStack = testkit.scrubStack;

test "oo::define definitionnamespace of Tcl 9.1 (TIP 524)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "namespace eval ::w {proc hello {} {return hi}}; oo::class create Meta {superclass oo::class}; oo::define Meta definitionnamespace ::w; Meta create K; oo::define K hello", "hi" },
        .{ "list [info class definitionnamespace Meta] [info class definitionnamespace Meta -instance] [info class definitionnamespace oo::class]", "::w {} ::oo::define" },
        // The words of ::oo::define are not there.
        .{ "catch {oo::define K method m {} {}} m; set m", "invalid command name \"method\"" },
        .{ "oo::class create P; oo::define P definitionnamespace -i ::w; oo::class create Q {superclass P}; oo::objdefine [Q new] hello", "hi" },
        .{ "oo::define P definitionnamespace -instance {}; info class definitionnamespace P -instance", "" },
        .{ "catch {oo::define P definitionnamespace -x ::w} m o; list $m [dict get $o -errorcode]", "{bad kind \"-x\": must be -class or -instance} {TCL LOOKUP INDEX kind -x}" },
        .{ "catch {oo::define oo::object definitionnamespace ::w} m; set m", "may not modify the definition namespace of the root classes" },
        .{ "catch {oo::define P definitionnamespace ::nowhere} m; set m", "namespace \"::nowhere\" not found" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo::define: the errors of export and of an unknown word (#980)" {
    try check(&.{
        .{ "oo::class create F; catch {oo::define F export} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"export name ?name ...?\"} {TCL WRONGARGS}" },
        .{ "oo::class create F; catch {oo::objdefine F unexport} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"unexport name ?name ...?\"} {TCL WRONGARGS}" },
        .{ "oo::class create F; catch {oo::define F nosuch} m o; list $m [dict get $o -errorcode]", "{invalid command name \"nosuch\"} {TCL LOOKUP COMMAND nosuch}" },
    });
}

test "coroutine: info coroutine gives the name after a rename (#2405)" {
    try check(&.{
        .{ "proc w {} { set a [info coroutine]; rename [info coroutine] ::fresh; lappend a [info coroutine]; yield; rename ::fresh ::third; lappend a [info coroutine]; yield $a }; coroutine ::first w; set r [::fresh]; ::third; list $r [info commands ::third]", "{::first ::fresh ::third} {}" },
    });
}

test "coroutine: the end removes the imports and the hidden name (#2599)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    const gone = "list [catch c m o] $m [dict get $o -errorcode] [info commands c] [info commands n::c]";
    const no_c = "1 {invalid command name \"c\"} {TCL LOOKUP COMMAND c} {} {}";
    try check(&.{
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; n::c; " ++ gone, no_c },
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; c; " ++ gone, no_c },
        // The body ends with an error.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1; error boom}; coroutine c g}; namespace import n::c; list [catch c m] $m [catch c m] $m", "1 boom 1 {invalid command name \"c\"}" },
        // An import of an import.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace eval m {namespace export c; namespace import ::n::c}; namespace import m::c; n::c; list [info commands m::*] [catch m::c m] $m " ++ "[" ++ gone ++ "]", "{} 1 {invalid command name \"m::c\"} {" ++ no_c ++ "}" },
        // An import of a command with a new name.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; rename n::c n::d; n::d; " ++ gone, no_c },
        // A delete trace calls the import.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1; return R}; coroutine c g}; namespace import n::c; trace add command n::c delete {apply {args {catch ::c ::m}}}; list [c] $m [catch c m] $m", "R {invalid command name \"::c\"} 1 {invalid command name \"c\"}" },
        // A delete trace makes a new command, which takes the import, and
        // a new import.
        .{ "namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; trace add command n::c delete {apply {args {proc ::n::c {} {return new}; namespace eval ::k {namespace import ::n::c}}}}; c; list [catch c] [n::c] [k::c]", "0 new new" },
        // Another import keeps its command.
        .{ "namespace eval n {namespace export *; proc g {} {yield 1}; proc p {} {return p}; coroutine c g}; namespace import n::*; c; list [p] [catch c]", "p 1" },
    });
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.interp));
        const r = try it.eval(
            \\proc g {} {yield 1; return R}
            \\proc two args {list [{*}$args] [catch $args m o] $m [dict get $o -errorcode]}
            \\set out {}
            \\coroutine c g; interp hide {} c
            \\lappend out [two interp invokehidden {} c]
            \\coroutine c g; interp hide {} c tok
            \\lappend out [two interp invokehidden {} tok]
            \\# A visible command has the name of the coroutine.
            \\coroutine c g; interp hide {} c; proc c {} {return visible}
            \\namespace export c; namespace eval k {namespace import ::c}
            \\lappend out [two interp invokehidden {} c] [c] [k::c]
            \\rename c {}
            \\# The command goes back with another name.
            \\coroutine c g; interp hide {} c; interp expose {} c d
            \\lappend out [two d] [interp hidden {}]
            \\# The delete trace of an import makes a command with the name of
            \\# another import.
            \\coroutine c g
            \\foreach n {x y} {namespace eval $n {namespace export c; namespace import ::c}}
            \\namespace eval z {namespace import ::y::c}
            \\interp hide {} c; proc c {} {return other}
            \\trace add command z::c delete {apply {args {foreach n {x y} {catch {rename ::${n}::c {}}; proc ::${n}::c {} {return new}}}}}
            \\interp invokehidden {} c
            \\lappend out [catch x::c m] $m [catch y::c m] $m
            \\# Each import runs its own delete trace.
            \\rename c {}; namespace delete x y z; set fired {}
            \\coroutine c g
            \\foreach n {x y z} {namespace eval $n {namespace import ::c}; trace add command ${n}::c delete [list apply {{n args} {lappend ::fired $n}} $n]}
            \\interp hide {} c; proc c {} {return other}
            \\interp invokehidden {} c
            \\lappend out [lsort $fired]
            \\join $out \n
        );
        try std.testing.expectEqualStrings(
            \\R 1 {invalid hidden command name "c"} {TCL LOOKUP HIDDENTOKEN c}
            \\R 1 {invalid hidden command name "tok"} {TCL LOOKUP HIDDENTOKEN tok}
            \\R 1 {invalid hidden command name "c"} {TCL LOOKUP HIDDENTOKEN c}
            \\visible
            \\visible
            \\R 1 {invalid command name "d"} {TCL LOOKUP COMMAND d}
            \\
            \\0
            \\new
            \\0
            \\new
            \\x y z
        , try it.str(r));
    }
}

test "oo: a forward that reaches itself is an error of the nesting (#2599)" {
    const deep = "1 {too many nested evaluations (infinite loop?)}";
    try check(&.{
        .{ "oo::class create A {forward k my k}; A create a; list [catch {a k} m] $m", deep },
        .{ "oo::class create A {forward p my q; forward q my p}; A create a; list [catch {a p} m] $m", deep },
        .{ "oo::class create A {forward k a k}; A create a; list [catch {a k} m] $m", deep },
        .{ "oo::class create A {forward unknown my}; A create a; list [catch {a foo} m] $m", deep },
        .{ "oo::class create A {superclass oo::class; forward new B new}; A create B {}; list [catch {B new} m] $m", deep },
        // The limit stops only the loop: a call after it works.
        .{ "oo::class create A {forward k my k; forward l my m; method m {} {return ok}}; A create a; catch {a k}; a l", "ok" },
    });
    if (!tcl.coro.supported) return error.SkipZigTest;
    try check(&.{
        .{ "oo::class create A {forward k my k}; A create a; coroutine c apply {{} {yield; list [catch {a k} m] $m}}; c", deep },
    });
    // A coroutine that waits in a forward or in `eval` adds no level to
    // the script that made it.
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.max_depth = 12;
    const r = try it.eval(
        \\oo::class create A {forward y yield}; A create a
        \\proc p {} {return ok}
        \\for {set i 0} {$i < 8} {incr i} {coroutine c$i a y 1; coroutine d$i eval {yield 1; expr 1}}
        \\set out [p]
        \\for {set i 0} {$i < 8} {incr i} {c$i; d$i}
        \\lappend out [p] [info commands {[cd][0-7]}]
    );
    try std.testing.expectEqualStrings("ok ok {}", try it.str(r));
}

test "coroutine: an ended coroutine gives back its stack (#2403)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("for {set i 0} {$i < 20} {incr i} { coroutine c$i apply {{} { yield 1; return 2 }}; c$i }");
    // At most 4 stacks wait in the pool for the next coroutine.
    try std.testing.expect(it.coro_stacks.items.len <= 4);
    _ = try it.eval("info commands c*");
    try std.testing.expectEqualStrings("", it.result.str);
}

test "coroutine: ended coroutines keep neither a stack nor the locals of a call (#2412)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The script names each ended coroutine, so a call site still holds
    // its command. A free frame must not keep the 1 MB local of a call.
    _ = try it.eval(
        \\proc w {} { yield; set big [string repeat x 1000000]; string length $big }
        \\proc round {} {
        \\    set s {}
        \\    for {set i 0} {$i < 12} {incr i} { coroutine ::r$i w; append s "::r$i\n" }
        \\    uplevel #0 $s
        \\}
    );
    // The collector scans the native stack, and a word of an old frame can
    // still point at an ended coroutine, so one round can keep a few MB:
    // how many depends on the registers and the stack, not on the script.
    // A leak grows with each round of 12 coroutines (12 MB), and old words
    // do not, so the test compares the memory after 1 and after 4 rounds.
    var used: [4]usize = undefined;
    for (&used) |*u| {
        _ = try it.eval("round");
        scrubStack();
        it.collect();
        u.* = it.memUsed();
    }
    // The pool keeps 4 stacks, and the rest is about 5 MB. The margin
    // holds several strings of 1 MB that old words still name (#2582). It
    // is less than the 12 strings of one round, and in Debug less than
    // one stack of 16 MB, so a leak of either still fails.
    try std.testing.expect(std.mem.min(usize, &used) < 4 * tcl.heap.coro_stack_bytes + (12 << 20));
    try std.testing.expect(used[3] < used[0] + (6 << 20));
}

test "oo: an object in its destroy is still an object (#2383)" {
    try check(&.{
        .{ "set r {}; oo::class create C { variable x; constructor {} { trace add variable x unset [list apply {{s args} { lappend ::r [info object isa object $s] }} [self]] } }; [C new] destroy; set r", "1" },
    });
}

test "a method links its declared variables to the cells of its object (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A recursive method, an upvar from a callee, an unset from outside
    // while a method runs, `info vars`, and a set after the unset.
    try std.testing.expectEqualStrings("6 {n x} 5 0 1 3 9", try evalStr(&it,
        \\oo::class create C {
        \\    variable x n
        \\    constructor {} { set x 0; set n 0 }
        \\    method sum {k} { if {$k == 0} { return $x }; incr x $k; my sum [expr {$k - 1}] }
        \\    method names {} { set x; lsort [info vars] }
        \\    method up {} { bump x; set x }
        \\    method gone {} { unset [self namespace]::x; info exists x }
        \\    method back {} { set x 3 }
        \\}
        \\proc bump {name} { upvar 1 $name v; incr v -1 }
        \\set c [C new]
        \\set r [list [$c sum 3] [$c names] [$c up] [$c gone]]
        \\lappend r [catch {set [info object namespace $c]::x}] [$c back]
        \\lappend r [set [info object namespace $c]::x 9]
        \\set r
    ));
    // The end of each object takes the counts of its cells away.
    const live = struct {
        fn count(x: *tcl.Interp) usize {
            var n: usize = 0;
            var e = x.var_links.iterator();
            while (e.next()) |kv| n += @intFromBool(kv.value_ptr.* != 0);
            return n;
        }
    }.count;
    const before = live(&it);
    _ = try it.eval(
        \\for {set i 0} {$i < 200} {incr i} { set o [C new]; $o sum 2; $o destroy }
    );
    try std.testing.expectEqual(before, live(&it));
}

test "an object keeps its own definitions apart, and a plain object keeps no bytes for them (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("{mix c} own 5 {f own w} ::M f w {mix c} own {f own w}", try evalStr(&it,
        \\oo::class create C { variable v; constructor {} { set v 1 }; method m {} { return c } }
        \\oo::class create M { method m {} { return [list mix [next]] } }
        \\set o [C new]
        \\oo::objdefine $o { method own {} { return own }; mixin M; variable w; filter f; method f args { next {*}$args } }
        \\oo::objdefine $o method w {} { set w 5; return $w }
        \\set c [oo::copy $o]
        \\list [$o m] [$o own] [$o w] [lsort [info object methods $o]] [info object mixins $o] [info object filters $o] [info object variables $o] [$c m] [$c own] [lsort [info object methods $c]]
    ));
    // The record of an object is small: its own definitions and its
    // cache of call chains are made only when it has them.
    try std.testing.expect(@sizeOf(@import("oo.zig").Object) <= 144);
}

test "a call links the plain declared variables of a method before its body (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The line of an error, a name that the body reads by a dynamic name,
    // and `info vars`, as in tclsh.
    try std.testing.expectEqualStrings("{    (class \"::B\" method \"boom\" line 3)} 2 {{x y} 3}", try evalStr(&it,
        \\oo::class create B {
        \\    variable x y
        \\    constructor {} { set x 1; set y 2 }
        \\    method boom {} {
        \\        set x 3
        \\        error bad
        \\    }
        \\    method dyn {n} { set $n }
        \\    method lv {} { list [lsort [info vars]] $x }
        \\}
        \\set b [B new]
        \\catch {$b boom} m o
        \\list [lsearch -inline -glob [split [dict get $o -errorinfo] \n] {*line*}] [$b dyn y] [$b lv]
    ));
}

test "a method reads an object variable that an unset removed and a set made again (ztcl#2460)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const r = try evalStr(&it,
        \\oo::class create V { variable x; method get {} { return $x } }
        \\set w [V new]
        \\set [info object namespace $w]::x 7
        \\set a [$w get]
        \\unset [info object namespace $w]::x
        \\set b [catch {$w get}]
        \\set [info object namespace $w]::x 9
        \\list $a $b [$w get]
    );
    try std.testing.expectEqualStrings("7 1 9", r);
}

test "a site of a method keeps its command across the namespaces of objects (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\proc f {} { return g }
        \\proc ::h {} { return gh }
        \\oo::class create P { method m {} { list [f] [::h] [my n] }; method n {} { return n } }
        \\set a [P new]; set b [P new]; set c [P new]
        \\set r [list [$a m] [$b m]]
        \\proc [info object namespace $b]::f {} { return own }
        \\lappend r [$a m] [$b m] [$c m]
        \\rename [info object namespace $b]::f {}
        \\namespace eval ::q { proc f {} { return q } }
        \\namespace eval [info object namespace $c] { namespace path ::q }
        \\lappend r [$a m] [$b m] [$c m]
        \\namespace eval ::oo::Obj999 { namespace path ::q }
        \\lappend r [namespace eval ::oo::Obj999 f]
    );
    try std.testing.expectEqualStrings("{g gh n} {g gh n} {g gh n} {own gh n} {g gh n} {g gh n} {g gh n} {q gh n} q", try it.str(got));
}

test "the plain instances of a class share its call chains (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\oo::class create A { method m {} { return A } }
        \\oo::class create B { superclass A; method m {} { return B[next] } }
        \\set x [B new]; set y [B new]
        \\set r [list [$x m] [$y m]]
        \\oo::objdefine $x method m {} { return X[next] }
        \\lappend r [$x m] [$y m] [[B new] m]
        \\oo::class create M { method m {} { return M[next] } }
        \\oo::objdefine $y mixin M
        \\lappend r [$x m] [$y m] [[B new] m]
        \\oo::define A method m {} { return A2 }
        \\lappend r [$x m] [$y m] [[B new] m]
        \\oo::define B filter f
        \\oo::define B method f {} { return F[next] }
        \\lappend r [$x m] [$y m] [[B new] m]
        \\$x destroy
        \\B destroy
        \\lappend r [info object isa object $y] [catch {$y m} e]
        \\set r
    );
    try std.testing.expectEqualStrings("BA BA XBA BA BA XBA MBA BA XBA2 MBA2 BA2 FXBA2 FMBA2 FBA2 0 1", try it.str(got));
}

test "a declared variable that the body does not name links at the first lookup by name (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\proc peek {n} { upvar 1 $n v; return $v }
        \\proc poke {n x} { upvar 1 $n v; set v $x }
        \\proc up {s} { uplevel 1 $s }
        \\oo::class create P {
        \\    variable a b c d
        \\    constructor {} { set a 1; set b 2; set c 3; set d 4 }
        \\    method geta {} { return $a }
        \\    method viaUpvar {} { peek b }
        \\    method viaPoke {} { poke c 30; return [my getc] }
        \\    method getc {} { return $c }
        \\    method viaUplevel {} { up {set d} }
        \\    method dyn {} { set n [string cat "" b]; set $n }
        \\    method vars {} { lsort [info vars] }
        \\    method locals {} { lsort [info locals] }
        \\    method exists {} { set n d; info exists $n }
        \\    method tr {} { set n c; set ::log {}; trace add variable $n write {apply {args {lappend ::log w}}}; my getc; poke c 5; set ::log }
        \\    method gl {} { global g; set g 7; set n b; return [set $n] }
        \\}
        \\set p [P new]
        \\set r {}
        \\foreach m {geta viaUpvar viaPoke viaUplevel dyn vars locals exists tr gl} { lappend r [$p $m] }
        \\lappend r [$p getc]
    );
    try std.testing.expectEqualStrings("1 2 30 4 2 {a b c d} {} 1 w 2 5", try it.str(got));
}
