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

test "coroutine: a variable that it made keeps no value of its calls (#2679)" {
    if (!tcl.coro.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The cells of `fill` go into the free list with a value of 20,000
    // bytes each. The global variable takes one of them, and it stays after
    // the coroutine. It must not name the others.
    _ = try it.eval(
        \\proc fill {} { foreach n {p q r} { set $n [string repeat $n 20000] }; return }
        \\proc job {n} { fill; upvar #0 made$n v; set v 1; yield }
        \\proc round {k} { for {set i 0} {$i < 100} {incr i} { coroutine c$k.$i job $k.$i; c$k.$i } }
        \\round 0
    );
    scrubStack();
    it.collect();
    const before = it.memUsed();
    _ = try it.eval("round 1; round 2");
    scrubStack();
    it.collect();
    // With the fault it is 8 MB.
    try std.testing.expect(it.memUsed() < before + 1_000_000);
}

/// A case of `checkOo`: the script, the result of Tcl 9.1, and the
/// result of Tcl 8.6, or null when it is the same.
const OoCase = struct { []const u8, []const u8, ?[]const u8 };

fn checkOo(cases: []const OoCase) !void {
    for (cases) |c| for ([_]tcl.interp.TclVersion{ .v9_1, .v8_6 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.event) | @backingInt(tcl.interp.Capability.interp));
        @import("testkit.zig").fakeEvents(&it);
        it.compute_limit = 10_000_000;
        const got = if (it.eval(c[0])) |r| try it.str(r) else |e| switch (e) {
            error.TclError => try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)}),
            else => return e,
        };
        const want = if (v == .v9_1) c[1] else c[2] orelse c[1];
        std.testing.expectEqualStrings(want, got) catch |e| {
            std.debug.print("level {s}, script: {s}\n", .{ @tagName(v), c[0] });
            return e;
        };
    };
}

test "oo: an export in a mixin does not change the methods of the class (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method k {} {return Ak}}; oo::class create M {unexport k}; A create a; oo::objdefine a mixin M; list [a k] [info object methods a -all]", "Ak {destroy k}", null },
        .{ "oo::class create A {method K {} {return Ak}}; oo::class create M {export K}; A create a; oo::objdefine a mixin M; list [catch {a K} m] $m [info object methods a -all]", "1 {unknown method \"K\": must be destroy} destroy", null },
        .{ "oo::class create A {method k {} {return Ak}; unexport k}; oo::class create M {method k {} {list Mk [catch next m] $m}}; A create a; oo::objdefine a mixin M; a k", "Mk 1 {no next method implementation}", null },
        .{ "oo::class create A {method k {} {return Ak}}; oo::class create M {method k {} {return [list Mk [next]]}; unexport k}; A create a; oo::objdefine a mixin M; oo::objdefine a export eval; a k", "Ak", null },
        .{ "oo::class create M {export K}; oo::class create A {mixin M; method K {} {return Ak}}; A create a; list [catch {a K} m] $m [info object methods a -all] [info class methods A -all]", "1 {unknown method \"K\": must be destroy} destroy {K destroy}", "1 {unknown method \"K\": must be K or destroy} {K destroy} {K destroy}" },
        .{ "oo::class create A {method k {} {return Ak}}; oo::class create M {method k {} {return Mk}}; A create a; oo::objdefine a mixin M; oo::objdefine a unexport k; list [catch {a k} m] $m", "0 Mk", "1 {unknown method \"k\": must be destroy}" },
        .{ "oo::class create S {method k {} {return Sk}; unexport k}; oo::class create A {superclass S; method k {} {next}}; oo::class create B {superclass A; unexport k}; oo::class create C {superclass A; export k}; B create b; list [[A new] k] [catch {b k} m] $m [[C new] k]", "Sk 1 {unknown method \"k\": must be destroy} Sk", null },
    });
}

test "oo: info class call and info object call give the chain of a public call (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method k {} {}; unexport k}; A create a; list [info class call A k] [info object call a k]", "{{unknown unknown ::oo::object {core method: \"unknown\"}}} {{unknown unknown ::oo::object {core method: \"unknown\"}}}", null },
        .{ "oo::class create A {method k {} {}; unexport k}; oo::class create B {superclass A; method k {} {}}; list [info class call B k] [info object call [B new] k]", "{{method k ::B method} {method k ::A method}} {{method k ::B method} {method k ::A method}}", null },
    });
}

test "oo: deletemethod and renamemethod of an export with no method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {export f; unexport g}; list [catch {oo::define A renamemethod f h} m] $m [catch {oo::define A deletemethod h g} m] $m [catch {oo::define A deletemethod h} m] $m", "0 {} 0 {} 1 {method h does not exist}", null },
        .{ "oo::class create A {export f; method k {} {}}; list [catch {oo::define A renamemethod k f} m o] $m [dict get $o -errorcode] [info class methods A]", "1 {method called f already exists} {TCL OO RENAME_OVER} k", null },
        .{ "oo::class create A; A create a; oo::objdefine a {export f; renamemethod f g; deletemethod g}; list [catch {oo::objdefine a deletemethod g} m] $m", "1 {method g does not exist}", null },
    });
}

test "oo: renamemethod keeps the export state (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method k {} {return K}; method Z {} {return Z}; renamemethod k K; renamemethod Z z}; A create a; list [info class methods A] [a K] [catch {a z} m] $m", "K K 1 {unknown method \"z\": must be K or destroy}", null },
        .{ "oo::class create A {method k {} {return K}}; list [catch {oo::define A renamemethod k k} m o] $m [dict get $o -errorcode] [catch {oo::define A renamemethod n n} m] $m [info class methods A]", "1 {cannot rename method to itself} {TCL OO RENAME_TO_SELF} 1 {method n does not exist} k", null },
    });
}

test "oo: a constructor that ends with a code other than ok is an error (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {return -code continue L}; destructor {lappend ::l d}}; list [catch {A create a} m o] $m [dict get $o -code] [dict get $o -errorcode] [dict get $o -errorinfo] [info commands a] $l", "1 L 1 NONE {L\n    while executing\n\"A create a\"} {} d", null },
        .{ "oo::class create A {constructor c {return -code $c L}}; lmap c {break return 7} {list [catch {A create a $c} m] $m [info commands a]}", "{1 L {}} {1 L {}} {1 L {}}", null },
        .{ "oo::class create A {constructor {} {return -level 2 L}}; proc p {} {A create a; return P}; list [catch p m] $m [info commands a]", "1 L {}", null },
        .{ "oo::class create A {constructor {} {return -code break L}}; oo::class create B {superclass A; constructor {} {list [catch next m] $m}}; oo::class create C {superclass A; constructor {} {next}}; list [B create b] [catch {C create c} m] $m", "::b 1 {invoked \"break\" outside of a loop}", null },
        .{ "oo::class create A {method <cloned> o {return -code continue L}; destructor {lappend ::l d}}; A create a; set l {}; list [catch {oo::copy a b} m] $m [info commands b] $l", "1 L {} d", null },
    });
}

test "oo: next with no next constructor or destructor is an error (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {next}}; list [catch {A create a} m o] $m [dict get $o -errorcode] [info commands a]", "1 {no next constructor implementation} {TCL OO NOTHING_NEXT} {}", null },
        .{ "oo::class create A {destructor {next}}; A create a; list [catch {a destroy} m o] $m [dict get $o -errorcode] [info commands a]", "1 {no next destructor implementation} {TCL OO NOTHING_NEXT} {}", null },
        .{ "oo::class create A {superclass oo::class; constructor s {next $s; lappend ::r [self next]}}; A create B {method k {} {return K}}; list [[B new] k] $r", "K {{::oo::class <constructor>}}", null },
        .{ "oo::class create A {constructor {} {nextto oo::object}}; list [catch {A new} m o] $m [dict get $o -errorcode]", "1 {constructor has no non-filter implementation by \"oo::object\"} {TCL OO CLASS_NOT_THERE}", null },
        .{ "oo::class create A {constructor {} {lappend ::r 1}; destructor {lappend ::r d1}}; oo::class create B {superclass A; constructor {} {next; nextto B}; destructor {next; nextto B}}; list [catch {B new} m] $m $r", "1 {constructor implementation by \"B\" not reachable from here} {1 d1}", null },
    });
}

test "oo: destroy gives the result of the destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {destructor {return 7}}; oo::class create B {superclass A; destructor {return x[next]}}; list [[A new] destroy] [[B new] destroy] [A destroy]", "7 x7 {}", null },
        .{ "oo::class create A {method destroy {} {return x[next]}; destructor {return 7}; method m {} {my destroy}}; list [[A new] destroy] [[A new] m]", "x7 x7", null },
        .{ "oo::class create A {destructor {return 7}}; A create a; list [rename a {}] [info commands a]", "{} {}", null },
    });
}

test "oo: self, my, and next in a call of an object that ended (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {[self] destroy; list [self] [info commands ::a] [self method] [self class] [catch {my k} m] $m [catch next m] $m}; method k {} {}}; A create a; a m", "{} {} m ::A 1 {invalid command name \"my\"} 1 {no next method implementation}", null },
        .{ "oo::class create A {method m {} {A destroy; list [self] [self method] [catch {self class} m] $m [self call]}}; A create a; a m", "{} m 1 {method not defined by a class} {{{method m object method}} 0}", "{} m 0 {} {{{method m {} method}} 0}" },
        .{ "oo::class create A {constructor {} {[self] destroy; lappend ::r [self]}}; list [catch {A create a} m] $m $r", "1 {object deleted in constructor} {{}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {lappend ::r [my destroy] [self] [info commands ::a] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {rename [self] {}; lappend ::r [self] [info commands ::a] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {namespace delete [namespace current]; lappend ::r [self] [info commands ::a] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {A destroy; lappend ::r [self] [info commands ::a] [info commands A] [catch {my k} m] $m; return Z}}; A create a; list [a destroy] $r", "Z {{} {} {} 1 {invalid command name \"my\"}}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {my destroy; lappend ::r [self] [info commands ::a] [my k]}}; A create a; list [rename a {}] $r [info commands a]", "{} {::a {} K} {}", null },
        .{ "oo::class create A {method k {} {return K}; destructor {A destroy; lappend ::r [self] [info commands ::a] [my k]}}; A create a; A create b; list [A destroy] $r [info commands ?]", "{} {::b ::a K} {}", null },
        .{ "oo::class create B {destructor {lappend ::r B}}; oo::class create A {superclass B; destructor {my destroy; lappend ::r [catch next m] $m}}; A create a; a destroy; set r", "1 {no next destructor implementation}", null },
        .{ "oo::class create foo; catch {oo::define foo {self {rename ::foo {}; error E}}} m o; dict get $o -errorinfo", "E\n    while executing\n\"error E\"\n    (in definition script for class object \"::foo\" line 1)\n    invoked from within\n\"self {rename ::foo {}; error E}\"\n    (in definition script for class \"::foo\" line 1)\n    invoked from within\n\"oo::define foo {self {rename ::foo {}; error E}}\"", null },
        .{ "oo::class create A {destructor {A destroy; lappend ::r [catch {self class} m] $m}}; set r {}; A create b; b destroy; set r", "0 {}", null },
        .{ "oo::class create A {constructor {} {A destroy; lappend ::r [catch {self class} m] $m}}; set r {}; catch {A create b}; set r", "0 {}", null },
        .{ "oo::class create A {method m {} {A destroy; lappend ::r [catch {self class} m] $m}}; set r {}; A create b; catch {b m}; set r", "1 {method not defined by a class}", "0 {}" },
        .{ "oo::class create A {destructor {A destroy; lappend ::r [self call]}}; set r {}; A create b; b destroy; set r", "{{{method <destructor> {} method}} 0}", null },
        .{ "oo::class create A {constructor {} {A destroy; lappend ::r [self call]}}; set r {}; catch {A create b}; set r", "{{{method <constructor> {} method}} 0}", null },
        .{ "oo::class create A {method m {} {A destroy; lappend ::r [self call]}}; set r {}; A create b; catch {b m}; set r", "{{{method m object method}} 0}", "{{{method m {} method}} 0}" },
        .{ "oo::class create A {method f args {A destroy; lappend ::r [self call]}; filter f; method m {} {}}; set r {}; A create b; catch {b m}; set r", "{{{filter f object method} {method m object method}} 0}", "{{{filter f {} method} {method m {} method}} 0}" },
    });
}

test "oo: self caller and self read the frame of the method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {list [catch {self caller} m] $m}; method n {} {my m}; method ap {} {apply {o {$o m}} [self]}; method ne {} {namespace eval :: [list [self] m]}; forward f my m; method tc {} {tailcall my m}; method up {} {uplevel 1 [list [self] m]}; method g {} {my f}}; A create a; lmap x {m n ap ne f tc up g} {a $x}", "{1 {caller is not an object}} {0 {::A ::a n}} {1 {caller is not an object}} {1 {caller is not an object}} {1 {caller is not an object}} {1 {caller is not an object}} {1 {caller is not an object}} {0 {::A ::a g}}", null },
        .{ "oo::class create A {method m {} {list [catch {self caller} m] $m}}; oo::class create B {superclass A; method m {} {next}; method k {} {my m}}; B create b; list [b m] [b k]", "{1 {caller is not an object}} {0 {::B ::b k}}", null },
        .{ "oo::class create A {constructor {} {lappend ::r [catch {self caller} m] $m}; destructor {lappend ::r [catch {self caller} m] $m}; method k {} {[A create q] destroy}}; A create a; a k; set r", "1 {caller is not an object} 0 {::A ::a k} 0 {::A ::a k}", null },
        .{ "proc p {} {self method}; oo::class create A {method m {} {uplevel #0 p}; method n {} {q}}; proc q {} {uplevel 1 {self method}}; A create a; list [a n] [catch {a m}]", "n 1", null },
    });
}

test "oo: my with no method goes to a scripted unknown (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {forward unknown my}; A create a; list [catch {a} m] $m [catch {a zz} m] $m", "1 {too many nested evaluations (infinite loop?)} 1 {too many nested evaluations (infinite loop?)}", null },
        .{ "oo::class create A {method unknown args {list U $args [self method]}; method m {} {my}}; A create a; list [a] [a m]", "{U {} unknown} {U {} unknown}", null },
        .{ "oo::class create A {method unknown args {next {*}$args}; method m {} {my}}; A create a; list [catch a m] $m [catch {a m} m] $m [catch {oo::object create b; b} m] $m", "1 {wrong # args: should be \"next method ?arg ...?\"} 1 {wrong # args: should be \"next method ?arg ...?\"} 1 {wrong # args: should be \"b method ?arg ...?\"}", null },
        .{ "oo::class create A {method m {} {my}}; A create a; list [catch {a m} m o] $m [dict get $o -errorcode]", "1 {wrong # args: should be \"my method ?arg ...?\"} {TCL WRONGARGS}", null },
    });
}

test "oo: the users of a mixin are in info class, and end with it (#2599)" {
    try checkOo(&.{
        .{ "oo::class create M; oo::class create A; A create x; M create m; oo::objdefine x mixin M; M create n; oo::define A mixin M; oo::class create S {superclass M}; list [info class instances M] [info class subclasses M] [info class instances M ::x*] [info class subclasses M ::A*]", "{::m ::x ::n} {::S ::A} ::x ::A", null },
        .{ "oo::class create M; oo::class create N; oo::class create A {mixin M}; A create a; oo::objdefine a mixin M N; oo::copy a b; oo::copy A B; list [info class instances M] [info class subclasses M] [oo::define A mixin] [oo::objdefine a mixin N] [info class instances M] [info class subclasses M] [b destroy] [B destroy] [info class instances M] [info class subclasses M] [info class instances N]", "{::a ::b} {::A ::B} {} {} ::b ::B {} {} {} {} ::a", null },
        .{ "oo::class create R {destructor {lappend ::r [self]}}; oo::class create M {superclass R}; M create m1; oo::class create S {superclass M}; oo::class create X {superclass R; mixin M}; R create r1; oo::objdefine r1 mixin M; M create m2; R create r2; oo::objdefine r2 mixin M; S create s1; X create x1; X create x2; M destroy; list $r [info commands {[mrsxMSXR]*[12MSX]}]", "{::x2 ::x1 ::s1 ::r2 ::m2 ::r1 ::m1} {}", null },
        .{ "oo::class create M; M create m; oo::objdefine m mixin M; info class instances M", "::m", null },
    });
}

test "oo: a mixin of an object itself adds no destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create M {destructor {lappend ::r M; next}}; oo::class create A {destructor {lappend ::r A}}; A create a; oo::objdefine a mixin M; a destroy; oo::define A mixin M; A create b; b destroy; set r", "A M A", null },
    });
}

test "oo: filter and mixin -append keep a second entry (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {filter m n m}; oo::define A filter -append n; oo::class create O; oo::objdefine O filter k k; list [info class filters A] [info object filters O]", "{m n m n} {k k}", null },
        .{ "oo::class create M; oo::class create A {mixin M}; oo::define A mixin -append M; A create a; oo::objdefine a {mixin M; mixin -append M}; list [info class mixins A] [info object mixins a] [info class instances M] [info class subclasses M]", "!class should only be a direct mixin once", "{::M ::M} {::M ::M} {::a ::a} {::A ::A}" },
        .{ "oo::class create A {method m {} {return m}; method f args {list F [next]}; filter f f}; [A new] m", "F m", null },
    });
}

test "oo: a filter has one place in a chain (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {return Am}; method n {} {return An}; filter n}; A create b; oo::objdefine b filter n m; list [info object call b x] [oo::define A method f args {next}] [oo::define A filter n f n] [info class call A x]", "{{filter m ::A method} {filter n ::A method} {unknown unknown ::oo::object {core method: \"unknown\"}}} {} {} {{filter n ::A method} {filter f ::A method} {unknown unknown ::oo::object {core method: \"unknown\"}}}", null },
        .{ "oo::class create D {method f args {next}}; oo::class create A {superclass D; method m args {next}; filter m n}; oo::class create B {superclass A; method m args {next}}; oo::class create C {superclass B; filter m f}; info class call C m", "{filter m ::B method} {filter m ::A method} {filter f ::D method} {method m ::B method} {method m ::A method}", null },
        .{ "oo::class create B {method m args {next}}; oo::class create D {mixin B}; oo::class create C {superclass B; mixin B D}; oo::class create A {mixin C; method m args {return m}}; A create b; oo::objdefine b {method m args {next}; filter m}; info object call b m", "{filter m ::B method} {filter m object method} {filter m ::A method} {method m ::B method} {method m object method} {method m ::A method}", null },
        .{ "oo::class create A; oo::class create C {method m {} {return C}}; oo::define A mixin C; oo::class create B {superclass A; method m {} {list B}}; list [info class call B m] [[B new] m]", "{{method m ::C method} {method m ::B method}} C", null },
    });
}

test "oo: a filter does not run for a call with no method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f args {lappend ::r F$args; next {*}$args}; filter f}; A create a; list [catch {a} m] $m [catch {a zz} m] $m $r", "1 {wrong # args: should be \"a method ?arg ...?\"} 1 {unknown method \"zz\": must be destroy or f} Fzz", null },
        .{ "oo::class create A {method f args {lappend ::r F$args; next {*}$args}; filter f; method unknown args {return U$args}; method g {} {my}}; A create a; list [a] [a zz] [a g] $r", "U Uzz U {Fzz F}", null },
    });
}

test "oo: info object isa typeof and isa mixin (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A; oo::class create M {superclass A}; oo::class create B; B create a; oo::objdefine a mixin M; list [info object isa typeof a A] [info object isa mixin a A] [info object isa typeof a M] [info object isa mixin a M] [info object isa typeof a B] [info object isa mixin a oo::object] [info object class a M]", "0 1 0 1 1 1 1", null },
        .{ "oo::class create A; oo::class create M {mixin A}; oo::class create B {mixin M}; oo::class create C {superclass B}; C create a; list [info object isa typeof a A] [info object isa mixin a A] [info object isa mixin a B]", "1 0 0", null },
    });
}

test "oo: info class and info object check the word count before the name (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try expectCase(&it, "oo::class create KC", "::KC");
    try expectCase(&it, "oo::class create KO; KO create ko", "::ko");
    const cases = [_][2][]const u8{
        .{ "catch {info class superclasses KC J} m; set m", "wrong # args: should be \"info class superclasses className\"" },
        .{ "catch {info class mixins KC J} m; set m", "wrong # args: should be \"info class mixins className\"" },
        .{ "catch {info class filters KC J} m; set m", "wrong # args: should be \"info class filters className\"" },
        .{ "catch {info class constructor KC J} m; set m", "wrong # args: should be \"info class constructor className\"" },
        .{ "catch {info class destructor KC J} m; set m", "wrong # args: should be \"info class destructor className\"" },
        .{ "catch {info class variables KC J} m; set m", "wrong # args: should be \"info class variables className\"" },
        .{ "catch {info class instances KC a b} m; set m", "wrong # args: should be \"info class instances className ?pattern?\"" },
        .{ "catch {info class subclasses KC a b} m; set m", "wrong # args: should be \"info class subclasses className ?pattern?\"" },
        // A bad word count wins over a name that is not an object.
        .{ "catch {info class mixins NoSuch x} m; set m", "wrong # args: should be \"info class mixins className\"" },
        .{ "catch {info object namespace ko J} m; set m", "wrong # args: should be \"info object namespace objName\"" },
        .{ "catch {info object filters ko J} m; set m", "wrong # args: should be \"info object filters objName\"" },
        .{ "catch {info object mixins ko J} m; set m", "wrong # args: should be \"info object mixins objName\"" },
        .{ "catch {info object variables ko J} m; set m", "wrong # args: should be \"info object variables objName\"" },
        .{ "catch {info object vars ko a b} m; set m", "wrong # args: should be \"info object vars objName ?pattern?\"" },
        .{ "catch {info object class} m; set m", "wrong # args: should be \"info object class objName ?className?\"" },
        .{ "catch {info object filters} m; set m", "wrong # args: should be \"info object filters objName\"" },
        .{ "catch {info object namespace} m; set m", "wrong # args: should be \"info object namespace objName\"" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: info object isa names the category in its error (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try expectCase(&it, "oo::class create IC; IC create io", "::io");
    const cases = [_][2][]const u8{
        .{ "list [catch {info object isa cls io} m] $m", "1 {bad category \"cls\": must be class, metaclass, mixin, object, or typeof}" },
        .{ "list [catch {info object isa m io} m] $m", "1 {ambiguous category \"m\": must be class, metaclass, mixin, object, or typeof}" },
        .{ "list [catch {info object isa \"\" io} m] $m", "1 {ambiguous category \"\": must be class, metaclass, mixin, object, or typeof}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: info class destructor gives the body (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try expectCase(&it, "oo::class create DC {destructor {return abc}}", "::DC");
    const cases = [_][2][]const u8{
        .{ "info class destructor DC", "return abc" },
        .{ "oo::class create D2; info class destructor D2", "" },
        .{ "oo::class create D3 {constructor {a b} {set a}}; info class constructor D3", "{a b} {set a}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: oo::copy of the root classes (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    const cases = [_][2][]const u8{
        .{ "set x [oo::copy oo::object]; list [info object isa class $x] [llength [info object methods $x]]", "1 0" },
        .{ "oo::class create K; set y [oo::copy K]; info object class $y", "::oo::class" },
        .{ "catch {oo::copy oo::class} m o; list $m [dict get $o -errorcode]", "{may not clone the class of classes} {TCL OO CLONING_CLASS}" },
        .{ "namespace eval ::nx {}; catch {oo::copy K kc ::nx} m o; list $m [dict get $o -errorcode]", "{::nx refers to an existing namespace} NONE" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: the words of self and the class of classes (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try expectCase(&it, "oo::class create C", "::C");
    const cases = [_][2][]const u8{
        .{ "oo::define C self method m {} {return 7}; C m", "7" },
        .{ "catch {oo::define C self oo::class x y} m; set m", "unknown method \"x\": must be create, destroy or new" },
        .{ "catch {oo::define C self nosuchword x} m; set m", "invalid command name \"nosuchword\"" },
        .{ "catch {oo::define C self method} m; set m", "wrong # args: should be \"method name args body\"" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: info class and info object methods take -localprivate at 8.6 (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try expectCase(&it, "oo::class create MC; MC create mo", "::mo");
    const cases = [_][2][]const u8{
        .{ "list [catch {info object methods mo -localprivate} m] $m", "0 {}" },
        .{ "list [catch {info class methods MC -al} m] $m", "0 destroy" },
        .{ "catch {info class methods MC -bogus} m; set m", "bad option \"-bogus\": must be -all, -localprivate, or -private" },
        .{ "catch {info class methods MC \"\"} m; set m", "ambiguous option \"\": must be -all, -localprivate, or -private" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: oo::define C self with no word is an error at 8.6 (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try expectCase(&it, "oo::class create SC", "::SC");
    const cases = [_][2][]const u8{
        .{ "catch {oo::define SC self} m; set m", "wrong # args: should be \"self arg ?arg ...?\"" },
        .{ "catch {oo::define SC self} m o; dict get $o -errorcode", "TCL WRONGARGS" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "oo: a code of a destructor goes to the background handler (#2599)" {
    try checkOo(&.{
        .{ "proc bgerror m {lappend ::r $m}; oo::class create A {destructor {return -code break R}}; A create a; oo::class create B {destructor {return -code 5 R}}; B create b; oo::class create C {destructor {continue}}; C create c; set r {}; rename a {}; rename b {}; namespace delete [info object namespace c]; update; set r", "{invoked \"break\" outside of a loop} {command returned bad code: 5} {invoked \"continue\" outside of a loop}", null },
    });
}

test "oo: the constructor of a mixin of a superclass runs first (#2599)" {
    try checkOo(&.{
        .{ "oo::class create M {constructor {} {lappend ::r cM; next}; destructor {lappend ::r dM; next}}; oo::class create A {constructor {} {lappend ::r cA; next}; destructor {lappend ::r dA; next}; mixin M}; oo::class create B {superclass A; constructor {} {lappend ::r cB; next}; destructor {lappend ::r dB; next}}; catch {B create b}; catch {oo::define B constructor {} {}; oo::define A constructor {} {}; oo::define M constructor {} {}; B create b}; catch {b destroy}; set r", "cM cB cA dM dB dA dM dB dA", null },
    });
}

test "a return in an event script is a background error (#2599)" {
    try checkOo(&.{
        .{ "proc bgerror m {lappend ::r $m}; oo::class create A {destructor {return -level 2 X}}; A create a; set r {}; rename a {}; update; set r", "{command returned bad code: 2}", null },
        .{ "proc bgerror m {lappend ::r $m}; foreach o {{-level 1 -code 0} {-level 0 -code 0} {-level 2 -code 3} {-level 0 -code 3} {-level 0 -code 7}} {::tcl::Bgerror M $o}; after 0 return; after 9 {set z 1}; vwait z; set r", "{command returned bad code: 2} {command returned bad code: 2} {invoked \"break\" outside of a loop} {command returned bad code: 7} {command returned bad code: 2}", null },
    });
}

test "oo: self filter gives the class or the object with the filter (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f args {self filter}}; oo::class create B {superclass A; filter f}; oo::class create C {superclass B; filter f}; C create c; set r [list [[B new] x] [c x]]; oo::objdefine c filter f; lappend r [c x]; oo::objdefine c {filter; method f args {self filter}}; lappend r [c x]; oo::objdefine c {filter f}; lappend r [c x]", "{::B class f} {::C class f} {::c object f} {::c object f} {::c object f}", null },
    });
}

test "oo: a filter of a mixin of a superclass runs first (#2599)" {
    try checkOo(&.{
        .{ "oo::class create D {method x args {next}; filter x}; oo::class create B {mixin D; method k args {next}}; oo::class create C {superclass B; filter k}; list [info class call C m] [info object call [C new] m]", "{{filter x ::D method} {filter k ::B method} {unknown unknown ::oo::object {core method: \"unknown\"}}} {{filter x ::D method} {filter k ::B method} {unknown unknown ::oo::object {core method: \"unknown\"}}}", null },
    });
}

test "oo: next to a method of oo::object after the end of the object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A; oo::class create B {superclass A; method f args {list [catch {next} m] $m [catch {next} m] $m}; filter f}; B create b; b destroy", "0 {} 0 {}", null },
        .{ "oo::class create A {forward m list 1; forward k list 2; method p {} {return p}}; oo::class create B {superclass A; method m {} {[self] destroy; next}; method p {} {[self] destroy; next}; export eval; method eval args {rename [self] {}; next list 1}}; B create b; set r [b m]; B create b; lappend r [catch {b p} m] $m; B create b; lappend r [b eval]", "1 1 {no next method implementation} 1", null },
        .{ "oo::class create A {method eval args {[self] destroy; next {*}$args}}; set n [llength [namespace children ::oo]]; for {set i 0} {$i < 20} {incr i} {[A new] eval {set ::zz [namespace current]}}; list $::zz [expr {[llength [namespace children ::oo]] - $n < 5}]", ":: 1", null },
    });
}

test "oo: a wrong count of arguments after next names next (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method q {} {}; forward m my; method f args {next}; filter f}; A create a; list [catch {a m} m] $m [catch {a m q 1} m] $m", "1 {wrong # args: should be \"next method ?arg ...?\"} 1 {wrong # args: should be \"next method ?arg ...?\"}", null },
        .{ "oo::class create B {forward m my; forward k lindex}; oo::class create A {superclass B; method q {} {}; method m args {next {*}$args}; method k args {nextto B}; method destroy args {next 1}; method varname args {next}; method eval args {next}; export varname eval; self method create args {next}; method <cloned> args {next}}; oo::define A self {unexport q}; A new; set a [A new]; set r {}; foreach s {{$a m} {$a m q 1} {$a m destroy 1} {$a k} {$a destroy} {$a varname} {$a eval} {A create} {oo::copy $a b}} {catch $s m; lappend r $m}; set r", "{wrong # args: should be \"next method ?arg ...?\"} {wrong # args: should be \"next q\"} {wrong # args: should be \"next\"} {wrong # args: should be \"nextto B list ?index ...?\"} {wrong # args: should be \"next\"} {wrong # args: should be \"next varName\"} {wrong # args: should be \"next arg ?arg ...?\"} {wrong # args: should be \"next objectName ?arg ...?\"} {wrong # args: should be \"next originObject\"}", null },
    });
}

test "oo: the error code of a lookup is a list (#2599)" {
    try checkOo(&.{
        .{ "set r {}; foreach s {{info object class {}} {info object class {a b}} {info class methods {}} {oo::define {} {}} {oo::objdefine {} {}} {[oo::object new] {}} {[oo::object new] {a b}} {oo::define oo::class deletemethod {a b}} {oo::define oo::class renamemethod {} x} {info class definition oo::class {}} {info object forward oo::class {a b}}} {catch $s m o; lappend r [dict get $o -errorcode]}; set r", "{TCL LOOKUP OBJECT {}} {TCL LOOKUP OBJECT {a b}} {TCL LOOKUP OBJECT {}} {TCL LOOKUP OBJECT {}} {TCL LOOKUP OBJECT {}} {TCL LOOKUP METHOD {}} {TCL LOOKUP METHOD {a b}} {TCL LOOKUP METHOD {a b}} {TCL LOOKUP METHOD {}} {TCL LOOKUP METHOD {}} {TCL LOOKUP METHOD {a b}}", null },
    });
}

test "oo: the level of a constructor, a destructor, and eval (#2599)" {
    try checkOo(&.{
        .{ "proc ok {a} {expr {$::n > $a - 3 && $::n <= $a}}; interp recursionlimit {} 100; oo::class create A {constructor {} {incr ::n; A new}}; catch {A new} m; set r [ok 50]; set n 0; oo::define A {constructor {} {}; destructor {incr ::n; A create b; b destroy}; method m {} {incr ::n; my eval {my m}}}; A create a; catch {a m} m; lappend r [ok 50]; set n 0; catch {a destroy} m; lappend r [ok 50] $m", "1 1 1 {too many nested evaluations (infinite loop?)}", null },
    });
}

test "oo: nextto from a filter to a later method (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {lappend ::r Am; my h}; method h {} {lappend ::r h}; method g {} {lappend ::r g; my h}}; oo::class create B {superclass A; method m {} {return B}; method f args {lappend ::r F; if {[llength $::r]<20} {my g}; nextto A {*}$args}; filter f}; B create b; b m; set r", "F g h Am F g h h", null },
        .{ "oo::class create A {forward m b h; method h {} {lappend ::r h}}; oo::class create B {superclass A; method m {} {return B}; method f args {lappend ::r [self target]; if {[lindex [self target] 1] eq \"m\"} {nextto A} else next}; filter f}; B create b; b m; set r", "{::B m} {::A h} h", null },
    });
}

test "oo: a code of a constructor that destroyed its object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor c {my destroy; return -code $c R}}; set r {}; foreach c {error break continue return 7} {lappend r [catch {A new $c} m o] $m [dict get $o -errorcode]}; set r", "1 R NONE 1 {object deleted in constructor} {TCL OO STILLBORN} 1 {object deleted in constructor} {TCL OO STILLBORN} 1 {object deleted in constructor} {TCL OO STILLBORN} 1 {object deleted in constructor} {TCL OO STILLBORN}", null },
    });
}

test "oo: a change of the class of an object with that class as a mixin (#2599)" {
    try checkOo(&.{
        .{ "oo::class create N; oo::class create M; M create m; oo::objdefine m mixin M; oo::objdefine m class N; set r [info class instances M]; M destroy; list $r [info commands m]", "::m {}", null },
        // Tcl 9.1 crashes here.
        .{ "oo::class create N; oo::class create M {superclass oo::class}; M create k; k create x; oo::define k destructor {k destroy}; list [catch {oo::objdefine k class N}] [info commands k] [info commands x] [info class instances N]", "0 {} {} {}", null },
        .{ "oo::class create A; oo::class create C; A create o; oo::objdefine o mixin C; oo::objdefine o class C; oo::objdefine o class A; oo::objdefine o mixin; set r [list [info class instances C]]; C destroy; lappend r [info commands o]", "{} o", null },
        .{ "oo::class create A {method foo {} {}; destructor {oo::objdefine A class oo::object; catch {my foo} ::m}}; A create a; rename a {}; list $m [info commands a]", "{unknown method \"foo\": must be <cloned>, destroy, eval, unknown, variable or varname} {}", null },
    });
}

test "oo: a destructor in a filter calls methods with filters (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f {} {lappend ::r f}; destructor {lappend ::r D; a f}; method m args {lappend ::r [self target]; if {[lindex [self target] 1] eq \"g\"} {my destroy; return}; next}; method g {} {}; filter m}; A create a; a g; set r", "{::A g} D {::A f} f", null },
        .{ "oo::class create A {method h {} {lappend ::r h}; constructor {} {lappend ::r C; my h}; method m args {lappend ::r F; if {[llength $::r]<4} {A create b}; next}; method g {} {}; filter m}; oo::class create B {superclass A; constructor {} {}}; B create a; a g; set r", "C F C F h h F", null },
    });
}

test "oo: a class that becomes an instance of its subclass (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A; oo::class create B {superclass A}; A create x; list [oo::objdefine A class B] [info commands {[ABx]}] [info object isa class A] [info object class A]", "{} A 0 ::oo::object", null },
        .{ "oo::class create C; oo::class create K; K create i; oo::define K destructor {oo::objdefine C class oo::object}; oo::objdefine K class C; info object isa class K", "0", null },
    });
}

test "package require TclOO needs no capability (#2599)" {
    try checkOo(&.{
        .{ "list [package require TclOO] [package present TclOO 1] [package provide TclOO] [expr {{TclOO} in [package names]}]", "1.3.1 1.3.1 1.3.1 1", "1.1.0 1.1.0 1.1.0 1" },
    });
}

test "a script in a deleted namespace makes nothing that stays (#2599)" {
    try checkOo(&.{
        .{ "namespace eval n {namespace delete ::n; proc new {} {}; set x 1}; list [namespace exists n] [info commands n::*] [info vars n::*]", "0 {} {}", null },
        .{ "namespace eval n {proc p {} {namespace delete ::n; proc q {} {return Q}; list [q] [namespace exists ::n] [catch {::n::q} m] $m [namespace current]}}; list [n::p] [namespace exists n] [info commands n::*]", "{Q 0 1 {invalid command name \"::n::q\"} ::n} 0 {}", null },
        .{ "namespace eval n {namespace delete ::n; namespace eval sub {proc q {} {return Q}}; set ::r [list [sub::q] [namespace exists sub] [namespace exists ::n::sub] [namespace children]]}; list $r [namespace exists n::sub] [info commands n::sub::*]", "{Q 1 0 ::n::sub} 0 {}", null },
        .{ "namespace eval n {namespace delete ::n; oo::class create C; set ::r [info object isa object C]}; list $r [llength [lsearch -all [info class instances oo::class] *n::*]]", "1 0", null },
        .{ "namespace eval n {namespace delete ::n; coroutine c eval {yield; yield}; set ::r [catch {c} m]}; list $r [info commands n::*]", "0 {}", null },
        .{ "namespace eval n {namespace delete ::n; list [catch {proc ::n::b {} {}} m] $m [catch {set ::n::k 1} m] $m [namespace exists n]}", "1 {can't create procedure \"::n::b\": unknown namespace} 1 {can't set \"::n::k\": parent namespace doesn't exist} 0", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; k; list [info exists v] [info exists ::n::v]}}; proc k {} {namespace delete ::n; set ::r [info exists ::n::v]}; list [n::p] $r", "{1 0} 0", null },
        .{ "namespace eval n {proc b {} {return old}; proc p {} {namespace delete ::n; namespace eval ::n {proc a {} {return new}; variable v 5}; list [::n::a] [catch {::n::b} m] $m [b]}}; list [n::p] [info commands n::*] [set n::v]", "{new 1 {invalid command name \"::n::b\"} old} ::n::a 5", null },
        .{ "namespace eval n {proc p {} {namespace delete ::n; namespace eval ::n {proc q {} {return Q}}; namespace delete ::n; list [catch {::n::q} m] $m [p2]}; proc p2 {} {return P2}}; list [n::p] [namespace exists n] [info commands n::*]", "{1 {invalid command name \"::n::q\"} P2} 0 {}", null },
        // Tcl 8.6.14 crashes here.
        .{ "namespace eval n {proc p {} {}; proc q {} {}; namespace delete ::n; proc p {} {}; proc q {} {}; proc r {} {}}; list [namespace exists n] [info commands n::*]", "1 {::n::p ::n::q}", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create B {destructor {lappend ::r dB; C create d}; method m {} {my destroy; lappend ::r after [catch {my m} e] $e [info commands d]}}; set r {}; catch {[B new] m}; set r", "dB after 1 {invalid command name \"my\"} d dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create B {destructor {lappend ::r dB; C create d}; method m {} {B destroy; lappend ::r after [catch {my m} e] $e [info commands d]}}; set r {}; catch {[B new] m}; set r", "dB after 1 {invalid command name \"my\"} d dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create B {method m {} {C create d; my destroy; lappend ::r after [catch {my m} e] $e [info commands d]}}; set r {}; catch {[B new] m}; set r", "after 1 {invalid command name \"my\"} d dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; oo::class create A {destructor {lappend ::r dA; C create d$::n}}; set n 0; oo::define A mixin A; oo::class create B {superclass A; method m {} {B destroy; lappend ::r after [catch {my m} e] $e [info commands d*]}}; set r {}; catch {[B new] m}; set r", "!may not mix a class into itself", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after [info commands d] [catch {d zz} e] $e}}; set r {}; n::p; set r", "after d 1 {unknown method \"zz\": must be destroy} dC", null },
        .{ "oo::class create C {destructor {lappend ::r dC [info commands ::n::*]}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after [info commands d] [catch {rename d {}} e] $e}}; set r {}; n::p; set r", "dC {} after d 0 {}", "dC {} after d 0 {}" },
        .{ "oo::class create C {destructor {lappend ::r dC}; method m {} {namespace delete [namespace current]; lappend ::r after [catch {my x} e] $e [catch {self} e] $e [info commands ::c]}}; C create c; set r {}; c m; lappend r [info commands c]; set r", "dC after 1 {invalid command name \"my\"} 0 {} {} {}", "dC after 1 {invalid command name \"my\"} 0 {} {} {}" },
        .{ "oo::class create C {destructor {lappend ::r dC}; method m {} {namespace delete [namespace current]; lappend ::r after [catch {my destroy} e] $e  [info commands ::c]}}; C create c; set r {}; c m; lappend r [info commands c]; set r", "dC after 1 {invalid command name \"my\"} {} {}", "dC after 1 {invalid command name \"my\"} {} {}" },
        .{ "oo::class create C {variable v; destructor {lappend ::r dC [info exists v]}; method m {} {set v 1; namespace delete [namespace current]; lappend ::r after [info exists v] [catch {::c k} e] $e}; method k {} {return K$v}}; C create c; set r {}; c m; lappend r [info commands c]; set r", "dC 1 after 1 1 {invalid command name \"::c\"} {}", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after; d destroy; lappend ::r x}}; set r {}; n::p; set r", "after dC x", null },
        .{ "oo::class create C {destructor {lappend ::r dC}}; namespace eval n {C create d; proc p {} {namespace delete ::n; namespace eval ::n {proc z {} {}}; lappend ::r after [catch {d zz} e] $e}}; set r {}; n::p; lappend r [info commands n::*]; set r", "after 1 {unknown method \"zz\": must be destroy} dC ::n::z", null },
        .{ "oo::class create C {destructor {lappend ::r dC [info commands]; error E}}; namespace eval n {C create d; proc p {} {namespace delete ::n; lappend ::r after; return R}}; proc bgerror m {lappend ::r $m}; set r {}; set r1 [n::p]; update; list $r1 [lsearch -all -inline $r {[dEa]*}]", "R {after dC E}", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; namespace delete n; list [catch {n::q}] [catch {::n::q}] [namespace which n::q] [namespace origin [lindex [list set] 0]] [catch {rename n::q zz}] [info commands n::q] [catch {namespace origin n::q}]", "1 1 {} ::set 1 {} 1", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; proc p {} {list [catch {n::q}] [namespace which n::q] [catch {rename n::q zz}] [catch {info body n::q}] [catch {info args n::q}]}; set r [p]; namespace delete n; lappend r [p]; lappend r [uplevel #0 {catch {n::q}}]", "0 ::n::q 0 1 1 {1 {} 1 1 1} 1", null },
        .{ "namespace eval a {namespace eval n {proc q {} {return q}; proc co {} {yield; list [q] [catch {n::q}]}}; proc p {} {list [catch {n::q}] [namespace which n::q]}}; coroutine c a::n::co; set r [a::p]; namespace delete a::n; list $r [a::p] [c]", "{0 ::a::n::q} {1 {}} {q 1}", null },
        .{ "proc q {} {return G}; namespace eval n {proc q {} {return q}; proc p {} {namespace delete ::n; list [q] [catch {n::q}] [namespace which q] [namespace which n::q] [catch {rename q {}} e] $e [q]}}; n::p", "q 1 ::n::q {} 0 {} G", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; namespace delete n; set r {}; lappend r [catch {trace add command n::q delete x}] [catch {interp alias {} zz {} n::q; zz}] [catch {namespace eval k {namespace import ::n::q}}] [catch {tailcall n::q}] [catch {[format n::q]}] [catch {{*}n::q}]; set r", "1 1 1 1 1 1", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; coroutine c n::co; namespace delete n; proc unknown args {return U$args}; list [n::q] [n::q]", "Un::q Un::q", null },
        .{ "namespace eval n {proc q {} {return q}; proc co {} {yield}}; proc p {} {n::q}; coroutine c n::co; set r [p]; namespace delete n; lappend r [catch p]; namespace eval n {proc q {} {return new}}; lappend r [p] [c] [p]", "q 1 new {} new", null },
        .{ "namespace eval n {variable v 5; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; list [catch {set ::n::v 6} e] $e [catch {set n::v 6} e] $e [catch {incr n::v} e] $e [catch {lappend ::n::v 6} e] $e [catch {append n::k 6} e] $e [info vars n::*] [info vars ::n::*] [catch {upvar #0 n::v z; set z} e] $e [catch {unset n::v} e] $e [catch {array set n::v {a b}} e] $e [c]", "1 {can't set \"::n::v\": parent namespace doesn't exist} 1 {can't set \"n::v\": parent namespace doesn't exist} 1 {can't read \"n::v\": parent namespace doesn't exist} 1 {can't set \"::n::v\": parent namespace doesn't exist} 1 {can't set \"n::k\": parent namespace doesn't exist} {} {} 1 {can't access \"n::v\": parent namespace doesn't exist} 1 {can't unset \"n::v\": no such variable} 1 {can't set \"n::v\": parent namespace doesn't exist} 5", null },
        .{ "namespace eval n {variable v 5; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; proc p {} {list [catch {set n::v 6} e] $e [catch {incr n::v} e] $e [catch {set n::v} e] $e [catch {global ::n::v; set v} e] $e [catch {variable ::n::v; set v} e] $e}; list [p] [c]", "{1 {can't set \"n::v\": parent namespace doesn't exist} 1 {can't read \"n::v\": parent namespace doesn't exist} 1 {can't read \"n::v\": no such variable} 1 {can't access \"::n::v\": parent namespace doesn't exist} 1 {can't access \"::n::v\": parent namespace doesn't exist}} 5", null },
        .{ "namespace eval n {proc co {} {yield}; proc q {} {return q}}; coroutine c n::co; namespace delete n; list [catch {rename n::q zz} e] $e [catch {rename ::n::q zz} e] $e [catch {rename n::q {}} e] $e [info procs n::*] [info commands n::*] [info commands zz]", "1 {can't rename \"n::q\": command doesn't exist} 1 {can't rename \"::n::q\": command doesn't exist} 1 {can't delete \"n::q\": command doesn't exist} {} {} {}", null },
        .{ "namespace eval n {proc co {} {yield; list [q] [catch {rename q r} e] $e [catch {r} e] $e}; proc q {} {return q}}; coroutine c n::co; namespace delete n; proc n {} {}; c", "q 0 {} 0 q", null },
        .{ "namespace eval n {proc co {} {yield}}; proc n {} {return N}; set ::n 5; coroutine c n::co; namespace delete n; list [catch n e] $e [catch ::n e] $e [set n] [set ::n] [namespace which n] [info commands n] [info vars n] [rename n m] [m]", "0 N 0 N 5 5 ::n n n {} N", null },
        .{ "namespace eval n {proc co {} {variable v 4; yield; list [info vars v] [info vars ::n::*] [info vars *] [namespace eval s {proc x {} {return X}; variable y 3}; list [info vars s::*] [catch s::x e] $e [catch {set s::y} e] $e [catch {set s::z 4} e] $e]}}; coroutine c n::co; namespace delete n; c", "v {} v {::n::s::y 0 X 0 3 0 4}", null },
        .{ "namespace eval n {variable v 5; variable a; array set a {x 1}; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; list [catch {set n::v} e] $e [catch {set e $n::v} e] $e [catch {set ::n::v} e] $e [catch {set e $::n::v} e] $e [catch {set n::a(x)} e] $e [catch {set e $::n::a(x)} e] $e [array exists n::a] [array exists ::n::a] [array names n::a] [namespace which -variable n::v] [catch {info exists n::v} e] $e", "1 {can't read \"n::v\": no such variable} 1 {can't read \"n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"n::a(x)\": no such variable} 1 {can't read \"::n::a(x)\": no such variable} 0 0 {} {} 0 0", null },
        .{ "namespace eval n {variable v 5; variable a; array set a {x 1}; proc co {} {variable v; yield; set v}}; coroutine c n::co; namespace delete n; proc p {} {list [catch {set n::v} e] $e [catch {set e $n::v} e] $e [catch {set ::n::v} e] $e [catch {set e $::n::v} e] $e [catch {set n::a(x)} e] $e [catch {set e $::n::a(x)} e] $e [array exists n::a] [array exists ::n::a] [array names n::a] [namespace which -variable n::v]}; p", "1 {can't read \"n::v\": no such variable} 1 {can't read \"n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"n::a(x)\": no such variable} 1 {can't read \"::n::a(x)\": no such variable} 0 0 {} {}", null },
        .{ "namespace eval n {variable v 5; proc co {} {variable v; yield; list $v [namespace which -variable v] [set v]}}; coroutine c n::co; namespace delete n; list [catch {expr {$n::v+1}} e] $e [catch {expr {$::n::v+1}} e] $e [catch {if {$n::v} {}} e] $e [c]", "1 {can't read \"n::v\": no such variable} 1 {can't read \"::n::v\": no such variable} 1 {can't read \"n::v\": no such variable} {5 ::n::v 5}", null },
    });
}

test "the namespaces of TclOO are there before the first object (#2599)" {
    try checkOo(&.{
        .{ "list [namespace exists ::oo::define] [namespace exists ::oo::objdefine] [namespace exists ::oo::Helpers]", "1 1 1", null },
        .{ "proc ::oo::define::tagged {n} {uplevel 1 [list method $n {} {return [self method]}]}; oo::class create A {tagged q}; [A new] q", "q", null },
        .{ "proc ::oo::objdefine::tag {n} {uplevel 1 [list method tag {} [list return $n]]}; oo::object create o; oo::objdefine o {tag 5}; o tag", "5", null },
        .{ "proc ::oo::Helpers::cb {m args} {list [uplevel 1 {namespace which my}] $m {*}$args}; oo::class create A {method k {} {cb z 1}}; list [string match {*my z 1} [[A new] k]] [catch {cb} m] $m", "1 1 {invalid command name \"cb\"}", null },
        .{ "namespace eval ::oo::Helpers {proc hi {} {return hi}}; oo::class create A {method k {} {hi}}; [A new] k", "hi", null },
        .{ "llength [lsearch -all -inline [info commands ::oo::define::*] *::method]", "1", null },
        // As in Tcl, a method finds them by the path of its namespace. A
        // global one was a new command for `pkg_mkIndex`.
        .{ "namespace children ::oo::Helpers; oo::class create A {method m {} {self}}; oo::class create B {superclass A; method m {} {list [next] [nextto A]}}; B create b; list [info commands next*] [info commands self] [b m] [catch {next} e] $e", "{} {} {::b ::b} 1 {invalid command name \"next\"}", null },
    });
}

test "a namespace that a script makes again while the old one runs (#2599)" {
    try checkOo(&.{
        // Two loads from the inside: the last namespace stays.
        .{ "proc load v {catch {namespace delete ::n}; namespace eval ::n {proc q {} {return hi}; proc w {} {load 2; load 3; q}}}; load 1; n::w; list [catch {n::q} m] $m [namespace exists n]", "0 hi 1", null },
        // The delete of the new one runs its traces at once, with a
        // coroutine that waits in the old one.
        .{ "set log {}; namespace eval n {proc w {} {yield; yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {}; trace add command p delete {apply {args {lappend ::log gone}}}}; namespace delete n; lappend log after; c; lappend log resumed; rename c {}; set log", "gone after resumed", null },
        // The end of the new one leaves the commands of the old one.
        .{ "namespace eval n {proc w {} {yield; p}; proc p {} {return P}}; coroutine c n::w; namespace delete n; namespace eval n {proc q {} {}}; namespace delete n; c", "P", null },
        // Each has an object of the same name, with its own end.
        .{ "set log {}; oo::class create C {destructor {lappend ::log d}; method m {} {return m}}; proc load v {catch {namespace delete n}; namespace eval n {C create o; proc w {} {yield; yield}}}; load 1; coroutine c n::w; load 2; lappend log 2; load 3; lappend log 3; c; c; list $log [n::o m]", "{2 d 3 d} m", null },
        // The end of the object deletes the namespace that the method runs in.
        .{ "oo::class create C {method m {} {namespace delete [namespace current]; list [catch {n2} r] $r}; destructor {proc n2 {} {return n2}}}; C create o; o m", "0 n2", null },
        // One that ends while an older one waits takes its commands, its
        // traces, and its objects with it.
        .{ "namespace eval n {proc w {} {yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {namespace delete ::n}; proc stale {} {return stale}}; n::p; namespace eval n {proc fresh {} {}}; list [lsort [info commands n::*]] [catch n::stale r] $r", "::n::fresh 1 {invalid command name \"n::stale\"}", null },
        .{ "set log {}; namespace eval n {proc w {} {yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {namespace delete ::n}; proc t {} {}; trace add command t delete {apply {args {lappend ::log gone}}}}; n::p; lappend log after; c; set log", "gone after", null },
        .{ "set log {}; oo::class create C {destructor {lappend ::log d}}; namespace eval n {proc w {} {yield}}; coroutine c n::w; namespace delete n; namespace eval n {proc p {} {namespace delete ::n}; C create o}; n::p; lappend log after; namespace eval n {C create o}; list $log [info object isa object n::o]", "{d after} 1", null },
        // A frame in a child that the old one made does not hold the new one.
        .{ "set log {}; namespace eval n {proc w {} {namespace delete ::n; namespace eval k {proc y {} {yield}}; k::y}}; coroutine c n::w; namespace eval n {proc p {} {}; trace add command p delete {apply {args {lappend ::log gone}}}}; namespace delete n; lappend log after; c; set log", "gone after", null },
        // A child and its parent that both ended, and the child comes again.
        .{ "namespace eval n {proc w {} {yield}; namespace eval k {proc w {} {yield}}}; coroutine c n::w; coroutine ck n::k::w; namespace delete n::k; namespace delete n; namespace eval n::k {proc fresh {} {return f}}; list [catch n::k::fresh r] $r [namespace exists n::k] [c] [ck] [n::k::fresh]", "0 f 1 {} {} f", null },
        .{ "namespace eval n {proc w {} {yield}; namespace eval k {proc w {} {yield; v}; proc v {} {return old}}}; coroutine c n::w; coroutine ck n::k::w; namespace delete n::k; namespace delete n; namespace eval n::k::z {proc fresh {} {return f}}; c; list [ck] [n::k::z::fresh] [namespace children n] [info commands n::k::*]", "old f ::n::k {}", null },
        // An ended namespace with a coroutine in each: all end.
        .{ "for {set i 0} {$i < 5} {incr i} {namespace eval n {proc w {} {yield}}; coroutine c$i n::w; namespace delete n}; namespace eval n {proc q {} {return q}}; for {set i 0} {$i < 5} {incr i} {c$i}; list [n::q] [info commands n::*]", "q ::n::q", null },
    });
}

test "the namespaces of the frames of a waiting coroutine are counted (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval a::b {proc w {} {yield; g}; proc g {} {yield}}; proc g {} {while 1 yield}");
    _ = try it.eval("coroutine x g; coroutine y a::b::w; coroutine z a::b::w");
    // `a` and `a::b`; the global namespace has no count.
    try std.testing.expect(@import("coro.zig").canHold(&it, "a"));
    try std.testing.expectEqual(2, it.coro_spaces.count());
    try std.testing.expect(!@import("coro.zig").canHold(&it, "b"));
    // One coroutine waits in another proc, one ends, and one is deleted.
    _ = try it.eval("y; z; x; z; rename y {}");
    try std.testing.expect(!@import("coro.zig").canHold(&it, "a"));
    try std.testing.expectEqual(0, it.coro_spaces.count());
    try std.testing.expect(!it.coro_uncounted);
}

test "a deleted namespace stays for each frame that runs in it (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {variable v 1; proc [namespace current]::h {} {return h}}; method f args {next; variable v; list [incr v] [h]}; filter f; method m {} {rename [self] {}}}; set r [list [[A new] m] [[A new] destroy]]; lappend r [info commands ::oo::*::h] [info vars ::oo::*::v]", "{2 h} {2 h} {} {}", null },
        .{ "oo::class create A {constructor {} {variable v 1}; method m {} {[self] destroy}}; oo::class create B {superclass A; method m {} {next; variable v; incr v}}; [B new] m", "2", null },
        .{ "namespace eval q {proc h {} {return h}; variable v 1; proc p {} {kill; variable v; list [catch h m] $m [incr v]}}; proc kill {} {namespace delete ::q}; q::p", "0 h 2", null },
        .{ "namespace eval q {proc h {} {return h}; variable v 1; proc p {} {uplevel 1 {namespace delete ::q}; variable v; list [catch h m] $m [incr v]}}; list [q::p] [info commands ::q::*]", "{0 h 2} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; uplevel #0 {m::q}; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; uplevel 1 {uplevel #0 {m::q}}; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; coroutine c apply {{} {yield; m::q}}; c; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; after 0 {m::q; set ::done 1}; vwait ::done; list [catch {q}] [info exists v]}; proc q {} {}}; namespace eval m {proc q {} {namespace delete ::n}}; list [n::p] [info commands n::*]", "{0 1} {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; yield; yield [list [catch {q}] [info exists v]]; q}; proc q {} {return Q}}; coroutine c n::p; namespace delete n; set r [list [c] [info commands n::*]]; proc ::x {} {}; x; list $r [c] [info commands c]", "{{0 1} {}} Q {}", null },
        .{ "namespace eval n {variable v 1; proc p {} {variable v; yield; q}; proc q {} {return Q}}; coroutine c n::p; namespace delete n; rename c {}; namespace eval n {info commands q}", "", null },
        .{ "oo::class create A {method m {} {uplevel #0 {namespace delete ::n}}}; oo::class create B {superclass A; method m {} {next}}; B create b; namespace eval n {proc p {} {b m; list [catch q]}; proc q {} {}}; list [n::p] [info commands n::*]", "0 {}", null },
        .{ "oo::class create B {forward m list fw}; oo::class create A {superclass B; method m {} {set ns [self namespace]; namespace eval $ns {proc h {} {return h}; variable v 1}; my variable v; namespace delete $ns; next; list [catch {h}] [info exists v]}}; [A new] m", "0 1", null },
        .{ "namespace eval n {proc w {} {yield}; coroutine cc w}; namespace delete n; list [catch {n::cc} e] $e [namespace exists n] [info commands n::*]", "1 {invalid command name \"n::cc\"} 0 {}", null },
        .{ "namespace eval n {namespace eval s {}; proc w {} {yield}; coroutine s::cc w}; namespace delete n; list [catch {n::s::cc} e] $e", "1 {invalid command name \"n::s::cc\"}", null },
        .{ "set r {}; namespace eval n {proc w {} {set v 1; trace add variable v unset {lappend ::r gone;#}; yield}; coroutine cc w}; trace add command n::cc delete {lappend ::r}; namespace delete n; set r", "::n::cc {} delete gone", null },
        .{ "set r {}; namespace eval n {proc w {} {namespace delete ::n; lappend ::r [info coroutine] [catch {yield 5} e] $e; return R}}; lappend r [catch {coroutine n::cc n::w} e] $e; lappend r [catch {n::cc} e] $e", "0 5 1 {invalid command name \"n::cc\"}", null },
        .{ "set r {}; namespace eval n {proc w {} {yield; namespace delete ::n; lappend ::r [info coroutine] [namespace current]; yield 7; lappend ::r after}; coroutine cc w; proc q {} {}}; lappend r [catch {n::cc} e] $e [catch {n::cc} e] $e", "{} ::n 0 7 1 {invalid command name \"n::cc\"}", null },
        .{ "namespace eval n {proc w {} {yield; q}; proc q {} {return Q}}; coroutine cc n::w; namespace delete n; list [catch {n::q}] [cc] [catch {cc}]", "1 Q 1", null },
        .{ "namespace eval m {namespace eval n {proc w {} {yield; q}; proc q {} {return Q}}}; coroutine cc m::n::w; namespace delete m; namespace eval m {proc a {} {}}; list [info commands m::*] [cc] [info commands m::*]", "::m::a Q ::m::a", null },
        .{ "namespace eval n {proc w {} {yield}; coroutine cc w; namespace export *}; namespace eval k {namespace import ::n::cc}; namespace delete n; list [info commands k::*]", "{}", null },
        .{ "namespace eval n {proc w {} {yield; set v 1; trace add variable v unset {namespace delete ::n;#}; yield}; coroutine cc w; cc}; list [catch {namespace delete n} e] $e [namespace exists n]", "0 {} 0", null },
        .{ "namespace eval n {proc w {} {yield}; coroutine cc w}; rename n::cc zz; namespace delete n; list [zz] [namespace exists n] [catch {zz}]", "{} 0 1", null },
        .{ "oo::class create C {method m {} {coroutine cc my w; return [info commands cc]}; method w {} {yield; return [self]}; destructor {lappend ::r d}}; set r {}; C create o; lappend r [o m]; o destroy; lappend r [catch {o m}] [info commands ::oo::Obj*::cc]", "cc d 1 {}", null },
        .{ "oo::class create C {method w {} {yield; return [self]}; destructor {lappend ::r d}}; set r {}; C create o; coroutine cc o w; o destroy; lappend r [info commands o] [catch {cc} e] $e", "d {} 0 {}", null },
    });
}

test "oo: next reaches a method that the call defines again (#2599)" {
    try checkOo(&.{
        .{ "proc who {} {return W}; oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {set r [next]; oo::define A method m {} {return A2}; lappend r [next]; oo::define A forward m who; lappend r [next]; oo::define A method m {} {return A3}; lappend r [next]; oo::define A deletemethod m; lappend r [catch {next} x] $x}}; [B new] m", "A1 A2 W A3 0 A3", null },
        .{ "oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {oo::define A deletemethod m; oo::define A method m {} {return A2}; next}}; [B new] m", "A1", null },
        .{ "proc who {} {return W}; oo::class create A {forward m who}; oo::class create B {superclass A; method m {} {oo::define A forward m list 2; set r [next]; oo::define A unexport m; lappend r [next]; oo::define A method m {} {return A2}; lappend r [next]}}; [B new] m", "2 2 A2", null },
        .{ "proc who {} {return W}; oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {oo::objdefine [self] method m {} {return O}; oo::define A method m {} {return A2}; next}}; [B new] m", "A2", null },
        .{ "oo::class create A {method m {} {set x 1; oo::define A forward m list W; lappend r [self method] $x [catch {error E} e] $e; lappend r [my m]}; method n {} {oo::define A method n {} {error N}; error M}; method k {} {oo::define A method k {} {return K2}; A destroy; return K1}}; A create a; list [a m] [catch {a n} e] $e [catch {a n} e] $e [a k]", "{m 1 1 E W} 1 M 1 N K1", null },
        .{ "oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {set r [next]; oo::define A private method m {} {return P}; lappend r [catch {next} x] $x}}; list [[B new] m]", "{A1 0 P}", "!invalid command name \"private\"" },
        .{ "oo::class create A {method m {} {return A1}}; oo::class create B {superclass A; method m {} {set r [next]; oo::define A private forward m list Q; lappend r [catch {next} x] $x; oo::define A method m {} {return A3}; lappend r [catch {next} x] $x}}; list [[B new] m] [catch {[A new] m} m] $m", "{A1 0 Q 0 A3} 0 A3", "!invalid command name \"private\"" },
    });
}

test "oo: next passes the methods with a body after the end of the object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method m {} {return A}}; oo::class create B {superclass A; method m args {return B}; method k args {return B}; method destroy {} {lappend ::r Bd; next}; method unknown args {lappend ::r Bu; next}}; oo::class create C {superclass B; method m {} {[self] destroy; next}; method destroy {} {rename [self] {}; list [catch {next} m] $m [catch {next 1} m] $m}; method unknown args {rename [self] {}; next}}; set r {}; list [catch {[C new] m} m] $m [[C new] destroy] [catch {[C new] zz} m] $m $r", "1 {no next method implementation} {0 {} 1 {wrong # args: should be \"next\"}} 1 {wrong # args: should be \"next method ?arg ...?\"} {}", null },
        // Tcl crashes here, or makes an object of the class that ended.
        .{ "oo::class create A {method variable args {[self] destroy; next {*}$args}; export variable}; catch {[A new] variable v} m; set m", "no next method implementation", null },
        .{ "oo::class create M {superclass oo::class; method create args {[self] destroy; next {*}$args}}; M create K; list [catch {K create x} m] $m [info commands x]", "1 {no next method implementation} {}", null },
    });
}

test "oo: the delete traces of the command of an object (#2599)" {
    try checkOo(&.{
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args [info commands a] [info object isa object a]}}}; a destroy; set r", "d {::a {} delete} a 1", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args [info commands a]}}}; A destroy; set r", "{::a {} delete} a d", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args [info commands a]}}}; rename a {}; set r", "{::a {} delete} a d", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; trace add command A delete {apply {args {lappend ::r $args [info commands A]}}}; A create a; A destroy; set r", "{::A {} delete} A d", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command [info object namespace a]::my delete {apply {args {lappend ::r [lindex $args 2]}}}; trace add command a delete {apply {args {lappend ::r $args}}}; a destroy; set r", "d {::a {} delete} delete", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args; proc ::a {} {return new}}}}; a destroy; list $r [info commands a] [catch {a} m] $m", "{d {::a {} delete}} a 0 new", null },
        .{ "set r {}; oo::class create A; A create a; trace add command a delete {apply {args {lappend ::r x; error E}}}; list [catch {a destroy} m] $m $r", "0 {} x", null },
        .{ "set r {}; oo::class create A; A create a; trace add command a delete {apply {args {lappend ::r [catch {a destroy} m] $m}}}; list [catch {a destroy} m] $m $r", "0 {} {0 {}}", null },
        .{ "set r {}; oo::class create A {method m {} {my destroy; return M}}; A create a; trace add command a delete {apply {args {lappend ::r $args}}}; list [a m] $r", "M {{::a {} delete}}", null },
        .{ "set r {}; oo::class create A {destructor {rename [self] {}}}; A create a; trace add command a delete {apply {args {lappend ::r $args}}}; a destroy; set r", "{::a {} delete}", null },
        .{ "set r {}; oo::class create A {destructor {lappend ::r d}}; A create a; trace add command a delete {apply {args {lappend ::r $args}}}; namespace delete [info object namespace a]; set r", "d {::a {} delete}", null },
        .{ "set r {}; oo::class create A; A create a; rename a b; trace add command b delete {apply {args {lappend ::r $args}}}; b destroy; set r", "{::b {} delete}", null },
        .{ "set r {}; oo::class create A {constructor {} {trace add command [self] delete {apply {args {lappend ::r $args}}}; error E}}; catch {A create a}; set r", "{::a {} delete}", null },
    });
}

test "oo: a copy of an object in its destructor has no destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {oo::copy [self] c}}}; set n 0; set r {}; A create b; b destroy; lappend r [llength [info class instances A]]; A destroy; set r", "D1 0", null },
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {oo::copy [self]}}}; set n 0; set r {}; A create b; b destroy; lappend r [llength [info class instances A]]; A destroy; set r", "D1 1", null },
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {oo::copy [self] c}}}; set n 0; set r {}; A create b; rename b {}; lappend r [llength [info class instances A]]; A destroy; set r", "D1 0", null },
        .{ "oo::class create A {destructor {lappend ::r D[incr ::n]; if {$::n<6} {lappend ::r [oo::copy [self] ::c]}}}; set n 0; set r {}; A create b; rename b {}; lappend r [llength [info class instances A]]; c destroy; A destroy; set r", "D1 ::c 1", null },
    });
}

test "oo: a destructor that a limit stops runs again (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set n 0; set r {}; oo::class create A {destructor {lappend ::r d; while {!$::n} {}}}; A create a");
    it.compute_limit = 10_000;
    try std.testing.expectError(error.TclError, it.eval("a destroy"));
    it.compute_limit = 1_000_000;
    try std.testing.expectEqualStrings("{d d} {}", try it.str(try it.eval("set n 1; a destroy; list $r [info commands a]")));
}

test "oo: info level gives the words of next and of a destructor (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {destructor {lappend ::r [info level 0] [self object] [self method] [self call]}}; set r {}; A create b; b destroy; A create b; rename b {}; A create b; A destroy; set r", "{} ::b <destructor> {{{method <destructor> ::A method}} 0} {} ::b <destructor> {{{method <destructor> ::A method}} 0} {} ::b <destructor> {{{method <destructor> ::A method}} 0}", null },
        .{ "oo::class create A {destructor {lappend ::r [info level 0]}}; oo::class create B {superclass A; destructor {lappend ::r [info level 0]; next}}; set r {}; B create b; B destroy; set r", "{} next", null },
        .{ "oo::class create A {constructor args {lappend ::r [info level 0]}}; oo::class create B {superclass A; constructor args {lappend ::r [info level 0]; next 1 2}}; set r {}; B create b 3; B new 4; B createWithNamespace k kk 5; set r", "!unknown method \"createWithNamespace\": must be create, destroy or new", null },
        .{ "oo::class create A {method m args {info level 0}}; oo::class create B {superclass A; method m args {list [nextto A 5 6]}}; [B new] m", "{nextto A 5 6}", null },
        .{ "oo::class create A {method m {a b} {info level 0}}; oo::class create B {superclass A; method m {a b} {next 1}}; list [catch {[B new] m 1 2} m] $m [catch {[B new] m} m] [string range $m 0 20]", "1 {wrong # args: should be \"next a b\"} 1 {wrong # args: should }", null },
    });
}

test "oo: each endless recursion gives the code TCL LIMIT STACK (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {constructor {} {A new}}; list [catch {A new} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method m {} {[self] m}}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {forward m my m}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method unknown args {my zz}}; list [catch {[A new] q} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method m {} {}; method f args {my m}; filter f}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "!key \"-errorcode\" not known in dictionary", null },
        .{ "oo::class create A {method m {} {my eval {my m}}}; list [catch {[A new] m} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {method <cloned> s {oo::copy $s}}; list [catch {oo::copy [A new]} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
        .{ "oo::class create A {destructor {[A new] destroy}}; list [catch {[A new] destroy} m o] $m [dict get $o -errorcode]", "1 {too many nested evaluations (infinite loop?)} {TCL LIMIT STACK}", null },
    });
}

test "oo: the type of the methods of oo::object (#2599)" {
    try checkOo(&.{
        .{ "oo::class create A {method f args {lappend ::r [self call]; next {*}$args}; filter f}; set r {}; oo::copy [A new]; set r", "{{{filter f ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} 0}", "{{{filter f ::A method} {method <cloned> ::oo::object method}} 0}" },
        .{ "oo::class create A {method <cloned> s {lappend ::r [self call]; next $s}}; set r {}; oo::copy [A new]; set r", "{{{method <cloned> ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} 0}", "{{{method <cloned> ::A method} {method <cloned> ::oo::object method}} 0}" },
        .{ "oo::class create A {method k {} {info object call [self] <cloned>}; method f args {self call}; filter f; export <cloned>}; list [info object call [A new] <cloned>] [[A new] <cloned> x]", "{{filter f ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} {{{filter f ::A method} {method <cloned> ::oo::object {core method: \"<cloned>\"}}} 0}", "{{filter f ::A method} {method <cloned> ::oo::object method}} {{{filter f ::A method} {method <cloned> ::oo::object method}} 0}" },
        .{ "set r {}; foreach m {<cloned> destroy eval unknown variable varname} {lappend r [info class methodtype oo::object $m]}; foreach m {create new createWithNamespace} {lappend r [catch {info class methodtype oo::class $m} e] $e}; set r", "{core method: \"<cloned>\"} {core method: \"destroy\"} {core method: \"eval\"} {core method: \"unknown\"} {core method: \"variable\"} {core method: \"varname\"} 0 {core method: \"create\"} 0 {core method: \"new\"} 0 {core method: \"createWithNamespace\"}", "method {core method: \"destroy\"} {core method: \"eval\"} {core method: \"unknown\"} {core method: \"variable\"} {core method: \"varname\"} 0 {core method: \"create\"} 0 {core method: \"new\"} 0 {core method: \"createWithNamespace\"}" },
    });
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

test "a coroutine runs the ensemble, the object, or the coroutine of its namespace and not the global one (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("in-ensemble got {A ::n::ob} {A ::n::ob} {{ob hi} {ob hi}} {B ::ob}", try it.str(try it.eval(
        \\foreach n {sub cor} { proc $n args { return global } }
        \\oo::class create A {method hi {} {return "A [self]"}}
        \\oo::class create B {method hi {} {return "B [self]"}}
        \\A create ::n::ob; B create ::ob
        \\proc log args {lappend ::log [lindex $args 0]}
        \\namespace eval n {
        \\    namespace ensemble create -command ::n::sub -map {x {::list in-ensemble}}
        \\    set r [list [coroutine c1 sub x]]
        \\    coroutine ::n::cor apply {{} {yield; yield got}}
        \\    lappend r [coroutine c2 cor] [coroutine c3 ob hi]
        \\    trace add execution ::n::ob {enter leave} ::log
        \\    lappend r [coroutine c4 ob hi]
        \\}
        \\lappend n::r $log [ob hi]
    )));
}

test "the call by a full name of a coroutine ends with its part, and not with the main program (#2599)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc p {} {yield 1; return 2}");
    for ([_][]const u8{ "coroutine c1 p", "coroutine c2 p", "c1", "coroutine c3 p", "c3", "c2" }) |s| {
        _ = try it.eval(s);
        try std.testing.expect(it.word_call == null);
    }
    // Two coroutines that live at one time, each on the method of its own object.
    try std.testing.expectEqualStrings("a b a b a b", try it.str(try it.eval(
        \\oo::class create C {constructor n {variable name $n}; method m {} {variable name; while 1 {yield $name}}}
        \\C create a a; C create b b
        \\set r [list [coroutine x a m] [coroutine y b m]]
        \\lappend r [x] [y] [x] [y]
    )));
}
