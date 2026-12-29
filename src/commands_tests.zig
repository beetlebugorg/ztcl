//! Tests of the table of commands: names, aliases, renames, packages, and
//! the built-in ensembles.
//!
//! Child interpreters are in interp_tests.zig and child_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const Case = testkit.Case;
const evalStr = testkit.evalStr;
const callCompact = testkit.callCompact;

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
    try std.testing.expectEqualStrings("A B", it.err.code.str);
    _ = it.fail("{s}", .{""}) catch {};
    try std.testing.expectEqualStrings("", it.result.str);
    try std.testing.expectEqualStrings("NONE", it.err.code.str);
    _ = it.fail("n {d} {s}", .{ 42, "t" }) catch {};
    try std.testing.expectEqualStrings("n 42 t", it.result.str);
    _ = it.fail("plain {{}}", .{}) catch {};
    try std.testing.expectEqualStrings("plain {}", it.result.str);
}

test "register takes a name from the global namespace, with or without the leading ::" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.register("::app::api::cb1", callCompact);
    try it.register("app::api::cb2", callCompact);
    try std.testing.expectEqualStrings("::app::api::cb1 ::app::api::cb2", try evalStr(&it, "lsort [info commands app::api::*]"));
    try std.testing.expect(it.findCommand("::app::api::cb1") != null);
    try std.testing.expect(it.findCommand("app::api::cb2") != null);
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "proc p {} {::app::api::cb1}; p"));
    try std.testing.expectEqualStrings("busy", try evalStr(&it, "proc q {} {app::api::cb2}; q"));
}

test "the table of commands keeps each name with its leading :: (#1905)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc p {} {}; namespace eval a {proc q {} {}}; rename p ::r");
    // The stored key is the full name, and a lookup takes either form.
    try std.testing.expectEqualStrings("::r", it.commands.fullKey("r").?);
    try std.testing.expectEqualStrings("::a::q", it.commands.fullKey("::a::q").?);
    try std.testing.expectEqualStrings("::set", it.commands.fullKey("set").?);
    try std.testing.expectEqualStrings("a::q", it.commands.getKey("a::q").?);
    try std.testing.expect(it.commands.get("::r") == it.commands.get("r"));
    try std.testing.expect(!it.commands.contains("p"));
    var iter = it.commands.iterator();
    while (iter.next()) |e| try std.testing.expect(!std.mem.startsWith(u8, e.key_ptr.*, "::"));
}

test "package unknown gets 0- with no version, and a bad code of its script is an error (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // package-3.15 and 3.42 of Tcl 9.1, in an eval as the suite runs
    // them.
    const got = try it.str(try it.eval(
        \\eval {
        \\proc pkgUnknown args {global x; set x $args; package provide [lindex $args 0] 2.0}
        \\package unknown pkgUnknown
        \\package require {a b}
        \\set r [list $x]
        \\package unknown {return ;#}
        \\lappend r [catch {package require foo 1} m] $m
        \\}
    ));
    try std.testing.expectEqualStrings("{{a b} 0-} 1 {bad return code: 2}", got);
}

test "auto_load makes a word command again after a rename to nothing (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.package));
    // rename-5.1 of Tcl.
    const got = try it.str(try it.eval(
        \\rename tcl_wordBreakBefore {}
        \\list [tcl_wordBreakBefore "ab cd" 4] [info procs tcl_wordBreakBefore]
    ));
    try std.testing.expectEqualStrings("3 tcl_wordBreakBefore", got);
}

test "an alias keeps a wrong # args message whose usage is no list (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // safe-11.7 of Tcl 9.1: the usage has two forms with "or" between.
    const got = try it.str(try it.eval(
        \\proc two args {return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "two a" or "two b"}}
        \\set j [interp create]
        \\interp alias $j t {} two x
        \\list [catch {interp eval $j t} m] $m
    ));
    try std.testing.expectEqualStrings("1 {wrong # args: should be \"two a\" or \"two b\"}", got);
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

test "the built-in ensembles of Tcl: a replaced command of a map is what the ensemble calls" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        // `info loaded` and the others go through the map, as in Tcl: a
        // proc made before the commands of the maps, a rename, a rename
        // to the name, and a command of a nested map.
        const got = try it.eval(
            \\proc use {} { string length abc }
            \\set a [use]
            \\proc ::tcl::string::length args {return P}
            \\rename ::tcl::info::hostname ::h
            \\proc ::tcl::info::hostname {} {return H}
            \\proc foo args {return F}
            \\rename ::tcl::info::level {}
            \\rename foo ::tcl::info::level
            \\proc ::tcl::binary::encode::base64 args {return B}
            \\list $a [use] [string length x] [info hostname] [info level] [binary encode base64 x] [binary encode hex A] [dict get {a 1} a]
        );
        try std.testing.expectEqualStrings("3 P P H F B 41 1", try it.str(got));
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

test "a map of info that keeps exists keeps the inline forms (ztcl#2316)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // ztk points `info loaded` at a proc of its own this way.
    var got = try it.eval(
        \\proc ::myLoaded args { return MINE }
        \\set m [namespace ensemble configure ::info -map]
        \\dict set m loaded ::myLoaded
        \\namespace ensemble configure ::info -map $m
        \\proc f {} { set n 0; for {set i 0} {$i < 3} {incr i} { incr n }; list $n [info exists n] [info exists zz] [info loaded] }
        \\f
    );
    try std.testing.expectEqualStrings("3 1 0 MINE", try it.str(got));
    try std.testing.expect(it.safe_epoch == it.epoch);
    // A map that sends exists elsewhere runs the general command.
    got = try it.eval(
        \\proc ::myExists args { return HIT }
        \\dict set m exists ::myExists
        \\namespace ensemble configure ::info -map $m
        \\f
    );
    try std.testing.expectEqualStrings("3 HIT HIT MINE", try it.str(got));
    try std.testing.expect(it.safe_epoch != it.epoch);
}

test "a renamed ::tcl::info::exists runs for `info exists` in a proc, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\proc f {} { info exists x }
        \\set a [f]
        \\rename ::tcl::info::exists ::xe
        \\proc ::tcl::info::exists args { return HIT }
        \\list $a [f]
    );
    try std.testing.expectEqualStrings("0 HIT", try it.str(got));
}

test "package files gives the files of the last load of a package in 9.1 (TIP 459)" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.package));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "writeFile pf-b.tcl {package provide pfb 1.0}; writeFile pf-a.tcl {package ifneeded pfb 1.0 {source pf-b.tcl}}", "" },
        .{ "source pf-a.tcl; package require pfb; package files pfb", "pf-a.tcl pf-b.tcl" },
        .{ "package forget pfb; package files pfb", "" },
        .{ "package files nosuch", "" },
        .{ "catch {package files} m; set m", "wrong # args: should be \"package files package\"" },
        .{ "file delete pf-a.tcl pf-b.tcl", "" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("package files pfb"));
}

test "the unknown handler of an alias target is found from the global namespace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("global global t1", try it.str(try it.eval(
        \\proc ::unknown args { return global }
        \\set c [interp create]
        \\$c alias bar noSuchCommand
        \\interp alias {} baz {} noSuchCommand
        \\namespace eval t1 { namespace unknown unknown; proc unknown args { return t1 }; set r [list [$::c eval bar] [baz]] }
        \\namespace eval t1 { namespace unknown ::t1::unk; proc unk args { return t1 }; lappend r [baz] }
    )));
}

test "a namespace keeps its exports, path, and unknown handler in its record (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const setup =
        \\namespace eval ::lib { proc hi {} { return hi }; namespace export h* }
        \\namespace eval ::app {
        \\    namespace path ::lib
        \\    namespace unknown {apply {args { return [list miss {*}$args] }}}
        \\}
    ;
    const probe =
        \\list [namespace eval ::lib {namespace export}] [namespace eval ::app {namespace path}] \
        \\    [namespace eval ::app {hi}] [namespace eval ::app {nope 1}] [namespace eval ::app {namespace unknown}] \
        \\    [namespace eval ::other {namespace path}] [namespace unknown]
    ;
    const want = "h* ::lib hi {miss nope 1} {apply {args { return [list miss {*}$args] }}} {} ::unknown";
    _ = try it.eval(setup);
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(probe)));
    // A compaction copies the records.
    try it.compact(&.{}, .{});
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(probe)));
    // The records go with their namespaces; a path drops a namespace
    // that is gone.
    try std.testing.expectEqualStrings("{} {} {} 0", try it.str(try it.eval(
        \\namespace delete ::lib
        \\set r [list [namespace eval ::app {namespace path}]]
        \\namespace delete ::app
        \\lappend r [namespace eval ::app {namespace path}] [namespace eval ::app {namespace unknown}]
        \\namespace eval ::lib {}
        \\lappend r [llength [namespace eval ::lib {namespace export}]]
    )));
}

test "the unknown handler of a missing alias target loads the global command (#2383)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.package));
    const script =
        \\set ::auto_index(missing) {proc ::missing {} {lappend ::info global}}
        \\set ::auto_index(::ns::missing) {proc ::ns::missing {} {lappend ::info ns}}
        \\set c [interp create]
        \\$c alias bar missing
        \\set ::info {}
        \\namespace eval ns { $::c eval bar }
        \\interp delete $c
        \\set ::info
    ;
    try std.testing.expectEqualStrings("global", try it.str(try it.eval(script)));
}

test "a subcommand found by its full name or its prefix gives the same result" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const both = [_]Case{
        .{ "array set a {x 1}; list [array ex a] [array exists nope]", "1 0" },
        .{ "list [namespace current] [namespace cu] [namespace eval ::p {namespace current}]", ":: :: ::p" },
        .{ "list [string is integer 12] [string is int x] [string is in 1]", "1 0 1" },
        .{ "catch {namespace c} m; set m", "unknown or ambiguous subcommand \"c\": must be children, code, current, delete, ensemble, eval, exists, export, forget, import, inscope, origin, parent, path, qualifiers, tail, unknown, upvar, or which" },
    };
    for ([_]bool{ false, true }) |nine| {
        try it.setTclVersion(if (nine) .v9_1 else .v8_6);
        for (both) |c| try std.testing.expectEqualStrings(c[1], try evalStr(&it, c[0]));
    }
    // A name that exists only in Tcl 9.1 is an error in 8.6 mode.
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("bad class \"dict\": must be alnum, alpha, ascii, control, boolean, digit, double, entier, false, graph, integer, list, lower, print, punct, space, true, upper, wideinteger, wordchar, or xdigit", try evalStr(&it, "catch {string is dict {a b}} m; set m"));
    try std.testing.expectEqualStrings("unknown or ambiguous subcommand \"default\": must be anymore, donesearch, exists, get, names, nextelement, set, size, startsearch, statistics, or unset", try evalStr(&it, "catch {array default get a} m; set m"));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1", try evalStr(&it, "string is dict {a b}"));
}

test "an unknown subcommand of info, namespace, clock, and file has the error code of Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    for ([_]bool{ false, true }) |nine| {
        try it.setTclVersion(if (nine) .v9_1 else .v8_6);
        // Tcl gives TCL LOOKUP SUBCOMMAND with the word, as it does for
        // `string bogus` and `dict bogus`; ztcl gave TCL LOOKUP INDEX
        // subcommand and dropped the word for `namespace ensemble`.
        for ([_][]const u8{ "info", "namespace", "clock", "file" }) |base| {
            const script = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s} bogus}} m o; dict get $o -errorcode", .{base});
            defer std.testing.allocator.free(script);
            try std.testing.expectEqualStrings("TCL LOOKUP SUBCOMMAND bogus", try evalStr(&it, script));
        }
        try std.testing.expectEqualStrings("TCL LOOKUP INDEX subcommand bogus", try evalStr(&it, "catch {namespace ensemble bogus} m o; dict get $o -errorcode"));
    }
}

test "an alias over a command keeps its imports, and a rename to its own name fails (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const got = try it.eval(
        \\namespace eval b { namespace export *; proc f {} { return old } }
        \\namespace eval a { namespace import ::b::f }
        \\interp alias {} b::f {} list new
        \\set r [list [a::f] [catch {rename a::f a::f} e] $e [catch {rename nosuch nosuch} e] $e]
    );
    try std.testing.expectEqualStrings("new 1 {can't rename to \"a::f\": command already exists} 1 {can't rename \"nosuch\": command doesn't exist}", try it.str(got));
}

test "a new command changes the epoch only when a cached lookup can change (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval(
        \\oo::class create P { method m {} { return [f] } }
        \\proc f {} { return g }
        \\namespace eval a {}
    );
    // A new object, a new global proc, and a new coroutine of a global
    // name keep the epoch.
    var e = it.epoch;
    _ = try it.eval("set o [P new]");
    try std.testing.expectEqual(e, it.epoch);
    _ = try it.eval("proc h {} {}");
    try std.testing.expectEqual(e, it.epoch);
    _ = try it.eval("coroutine co apply {{} {yield 1; return 2}}");
    try std.testing.expectEqual(e, it.epoch);
    // A proc in a namespace, a replaced proc, and a key with an odd
    // "Obj" change it.
    _ = try it.eval("proc a::f {} {}");
    try std.testing.expect(e != it.epoch);
    e = it.epoch;
    _ = try it.eval("proc h {} {return 1}");
    try std.testing.expect(e != it.epoch);
    e = it.epoch;
    _ = try it.eval("proc a::Obj1 {} {}");
    try std.testing.expect(e != it.epoch);
    e = it.epoch;
    _ = try it.eval("set o2 [P new]");
    try std.testing.expect(e != it.epoch);
    // A cached site sees each change: `f` of the method gives the proc
    // of the namespace of the object after it is made.
    const got = try it.eval(
        \\set r [$o m]
        \\proc [info object namespace $o]::f {} { return own }
        \\lappend r [$o m] [$o2 m]
    );
    try std.testing.expectEqualStrings("g own g", try it.str(got));
}

test "the recent dynamic names keep their commands only for the epoch (ztcl#2469)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const got = try it.eval(
        \\oo::class create P { variable v; constructor {x} { set v $x }; method v {} { return $v } }
        \\set objs {}
        \\for {set i 0} {$i < 5} {incr i} { lappend objs [P new $i] }
        \\proc sum {objs} { set t {}; foreach o $objs { lappend t [catch {$o v} r] }; return $t }
        \\set r [sum $objs]
        \\lappend r [sum $objs]
        \\[lindex $objs 2] destroy
        \\rename [lindex $objs 3] ::q
        \\proc [lindex $objs 4] {} { return proc }
        \\lappend r [sum $objs]
    );
    try std.testing.expectEqualStrings("0 0 0 0 0 {0 0 0 0 0} {0 0 1 1 1}", try it.str(got));
}

test "commands: a loop that makes and removes commands keeps free slots in the table" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval(
        \\for {set i 0} {$i < 5000} {incr i} { proc zq$i {} {}; rename zq$i {} }
    );
    // A lookup of a missing name stops at the first free slot.
    const t = &it.commands.map;
    const md: [*]const u8 = @ptrCast(t.metadata.?);
    var free: usize = 0;
    for (0..t.capacity()) |j| {
        if (md[j] == 0) free += 1;
    }
    try std.testing.expect(free >= (t.capacity() - t.count()) / 2);
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands zq*")));
}

/// The result of each script of `cases` in a new interpreter of the
/// version `ver`, against the text that tclsh gives.
fn expectAs(ver: tcl.interp.TclVersion, setup: []const u8, cases: []const [2][]const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(ver);
    _ = try it.eval(setup);
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} r; set r", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

const versions = [_]tcl.interp.TclVersion{ .v8_6, .v9_1 };

test "a last parameter args with a default value gets the words that are left (ztcl#2636)" {
    for (versions) |ver| try expectAs(ver,
        \\proc p {a {args x}} {return a=$a,args=$args}
        \\oo::class create C {method m {{args x}} {return $args}}
        \\C create c
    , &.{
        .{ "p 1", "a=1,args=" },
        .{ "p 1 2 3", "a=1,args=2 3" },
        .{ "c m 1 2", "1 2" },
        .{ "apply {{{args x}} {return $args}} 1 2", "1 2" },
        .{ "list [info args p] [info default p args d] $d", "{a args} 1 x" },
        .{ "p", "wrong # args: should be \"p a ?args?\"" },
        // Only the last parameter is special.
        .{ "apply {{{args x} b} {list $args $b}} 1 2", "1 2" },
        .{ "proc q args {}; list [info default q args e] $e", "0 {}" },
    });
}

test "a run of more than two colons in a name is one separator (ztcl#2637)" {
    for (versions) |ver| try expectAs(ver, "namespace eval ::a::b {variable k 7; variable arr; array set arr {q 1}}", &.{
        .{ "set ::a::::b::x 1; list $::a::b::x [info exists ::a:::b::::x]", "1 1" },
        .{ "incr ::a:::b::x; append a::::b:::x 0; set :::a::b::x", "20" },
        .{ "proc ::a::::b::p {} {namespace current}; list [::a::b::p] [info procs ::a:::b::*]", "::a::b ::a::b::p" },
        .{ "upvar 0 ::a::b::::list v; set v 5; set ::a::b::list", "5" },
        .{ "proc g {} {global a::::b::k; incr k}; g", "8" },
        .{ "proc n {} {variable ::a::::b::k; incr k}; n", "9" },
        .{ "proc e {} {incr ::a:::b::arr(q)}; e; e", "3" },
        .{ "info vars ::a::::b::k", "::a::b::k" },
        .{ "namespace eval ::a {set b:::k}", "9" },
        .{ "unset ::a:::b::k; info exists ::a::b::k", "0" },
        .{ "set ::a:::no::x 1", "can't set \"::a:::no::x\": parent namespace doesn't exist" },
    });
}

test "info args, body, default, and procs of a proc with an execution trace (ztcl#2638)" {
    for (versions) |ver| try expectAs(ver, "proc h {x {y 2} args} {return $x}; trace add execution h {enter leave} {apply {args {}}}", &.{
        .{ "info args h", "x y args" },
        .{ "info body h", "return $x" },
        .{ "list [info default h y d] $d", "1 2" },
        .{ "list [info procs h] [info procs ::h*]", "h ::h" },
        .{ "trace add execution list enter {apply {args {}}}; info args list", "\"list\" isn't a procedure" },
        .{ "trace remove execution h {enter leave} {apply {args {}}}; list [info args h] [h 4]", "{x y args} 4" },
    });
}

test "Tcl 8.6: incr and array set find a relative name in the global namespace (ztcl#2642)" {
    const setup =
        \\namespace eval ::a {variable v 1; variable t; set t(m) 1; variable w}
        \\namespace eval ::b {variable n}
    ;
    try expectAs(.v8_6, setup, &.{
        .{ "namespace eval ::b {incr a::v}", "2" },
        .{ "proc ::b::p {} {incr a::v}; ::b::p", "3" },
        .{ "namespace eval ::b {incr a::t(m)}; set ::a::t(m)", "2" },
        .{ "namespace eval ::a {array set b::n {k 1}}; array get ::b::n", "k 1" },
        .{ "namespace eval ::b {incr a::none}", "can't read \"a::none\": parent namespace doesn't exist" },
        .{ "namespace eval ::b {array set a::none {k 1}}", "can't set \"a::none\": parent namespace doesn't exist" },
    });
    try expectAs(.v9_1, setup, &.{
        .{ "namespace eval ::b {incr a::v}", "can't read \"a::v\": parent namespace doesn't exist" },
        .{ "namespace eval ::a {array set b::n {k 1}}", "can't set \"b::n\": parent namespace doesn't exist" },
    });
}

test "the mark of variable goes with its namespace (ztcl#2644)" {
    for (versions) |ver| try expectAs(ver, "proc look {n} {upvar #0 $n link; info exists link}", &.{
        .{ "namespace eval N {variable x}; namespace delete N; namespace eval N {}; look ::N::x; info vars ::N::*", "" },
        .{ "namespace eval N {variable y; namespace delete ::N}; namespace eval N {}; look ::N::y; info vars ::N::y", "" },
        .{ "namespace eval N::M {variable x}; namespace delete N; namespace eval N::M {}; look ::N::M::x; info vars ::N::M::*", "" },
        .{ "namespace eval N {variable x}; info vars ::N::*", "::N::x" },
        .{ "oo::class create D {constructor {} {variable w}}; D create o; set n [info object namespace o]; o destroy; namespace eval $n {}; look ${n}::w; info vars ${n}::w", "" },
    });
}

// The errorCode of the info and try lookups, and the words of `return`,
// as tclsh 8.6.16 gives them. Each case fails before the change that
// added the errorCode (or fixed the result of `return`).
test "the errorCode of info and try, and the words of return, match Tcl 8.6" {
    try expectAs(.v8_6, "", &.{
        .{ "list [catch {info body set} m] $m $::errorCode", "1 {\"set\" isn't a procedure} {TCL LOOKUP PROCEDURE set}" },
        .{ "list [catch {info args set} m] $m $::errorCode", "1 {\"set\" isn't a procedure} {TCL LOOKUP PROCEDURE set}" },
        .{ "list [catch {info default set a v} m] $m $::errorCode", "1 {\"set\" isn't a procedure} {TCL LOOKUP PROCEDURE set}" },
        .{ "list [catch {info level 99} m] $m $::errorCode", "1 {bad level \"99\"} {TCL LOOKUP STACK_LEVEL 99}" },
        .{ "list [catch {info level -1} m] $m $::errorCode", "1 {bad level \"-1\"} {TCL LOOKUP STACK_LEVEL -1}" },
        .{ "list [catch {try {expr 1} on error {m}} m] $m $::errorCode", "1 {wrong # args to on clause: must be \"... on code variableList script\"} {TCL OPERATION TRY ON ARGUMENT}" },
        .{ "list [catch {try {expr 1} trap X} m] $m $::errorCode", "1 {wrong # args to trap clause: must be \"... trap pattern variableList script\"} {TCL OPERATION TRY TRAP ARGUMENT}" },
        .{ "list [catch {try {expr 1} finally} m] $m $::errorCode", "1 {wrong # args to finally clause: must be \"... finally script\"} {TCL OPERATION TRY FINALLY ARGUMENT}" },
        // `return` takes the last word as its result when the count of
        // words is even, and the empty string otherwise.
        .{ "proc p {} {return a b c}; p", "c" },
        .{ "proc p {} {return a b c d}; p", "" },
        .{ "proc p {} {return a b}; p", "" },
        .{ "proc p {} {return a}; p", "a" },
        // Tcl reads the clauses of `try` in order: a word that is not
        // on, trap, or finally is a bad handler type, a finally that is
        // not last is an error, and a variableList of more than two
        // words is accepted at 8.6.
        .{ "list [catch {try {expr 1} garbage} m] $m $::errorCode", "1 {bad handler type \"garbage\": must be finally, on, or trap} {TCL LOOKUP INDEX {handler type} garbage}" },
        .{ "list [catch {try {expr 1} finally a b} m] $m $::errorCode", "1 {finally clause must be last} {TCL OPERATION TRY FINALLY NONTERMINAL}" },
        .{ "list [catch {try {expr 1} on error {m} {set m} no} m] $m $::errorCode", "1 {bad handler type \"no\": must be finally, on, or trap} {TCL LOOKUP INDEX {handler type} no}" },
        .{ "list [catch {try {expr 1} finally {set x} on ok {v} {set v}} m] $m $::errorCode", "1 {finally clause must be last} {TCL OPERATION TRY FINALLY NONTERMINAL}" },
        .{ "catch {try {error e} on error {a b c} {}} m; set m", "" },
        // A read of the absent names errorCode and errorInfo, plain or with
        // a leading ::, is TCL READ VARNAME; any other name is a lookup.
        .{ "unset -nocomplain ::errorCode ::errorInfo; list [catch {set errorCode} m] $m $::errorCode", "1 {can't read \"errorCode\": no such variable} {TCL READ VARNAME}" },
        .{ "unset -nocomplain ::errorCode ::errorInfo; list [catch {set ::errorInfo} m] $m $::errorCode", "1 {can't read \"::errorInfo\": no such variable} {TCL READ VARNAME}" },
        .{ "unset -nocomplain ::errorCode ::errorInfo; list [catch {set ::n::errorCode} m] $m $::errorCode", "1 {can't read \"::n::errorCode\": no such variable} {TCL LOOKUP VARNAME ::n::errorCode}" },
        .{ "unset -nocomplain ::errorCode ::errorInfo; list [catch {set errorCodeX} m] $m $::errorCode", "1 {can't read \"errorCodeX\": no such variable} {TCL LOOKUP VARNAME errorCodeX}" },
    });
}

test "array errors name the option or the search id in the error code, as in tclsh 8.6.16" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Tcl appends the bad word to TCL LOOKUP INDEX and to TCL LOOKUP
    // ARRAYSEARCH, and array set with an odd list uses TCL ARGUMENT FORMAT.
    try std.testing.expectEqualStrings("{list must have an even number of elements} {TCL ARGUMENT FORMAT}", try evalStr(&it, "catch {array set A {a 1 b}} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{bad option \"-bogus\": must be -exact, -glob, or -regexp} {TCL LOOKUP INDEX option -bogus}", try evalStr(&it, "catch {array names A -bogus x} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{illegal search identifier \"bogus\"} {TCL LOOKUP ARRAYSEARCH bogus}", try evalStr(&it, "array set A {a 1}; catch {array nextelement A bogus} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{search identifier \"s-9-B\" isn't for variable \"A\"} {TCL LOOKUP ARRAYSEARCH s-9-B}", try evalStr(&it, "array set A {a 1}; catch {array nextelement A s-9-B} m o; list $m [dict get $o -errorcode]"));
}

test "array statistics checks its argument count first, as in tclsh 8.6.16" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Tcl reads the one arrayName before it looks the variable up, so an
    // extra word is wrong # args, also for a name that is no array.
    try std.testing.expectEqualStrings("{wrong # args: should be \"array statistics arrayName\"} {TCL WRONGARGS}", try evalStr(&it, "array set A {a 1}; catch {array statistics A x} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{wrong # args: should be \"array statistics arrayName\"} {TCL WRONGARGS}", try evalStr(&it, "set B s; catch {array statistics B x} m o; list $m [dict get $o -errorcode]"));
}

test "foreach and lmap read the varlist of a pair before its list, as in tclsh 8.6.16" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The word \{ is the value "{", an open brace that a list cannot
    // parse; the empty varlist of the pair is still the error first.
    try std.testing.expectEqualStrings("{foreach varlist is empty} {TCL OPERATION FOREACH NEEDVARS}", try evalStr(&it, "catch {foreach {} \\{ b \\{ {}} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{lmap varlist is empty} {TCL OPERATION LMAP NEEDVARS}", try evalStr(&it, "catch {lmap {a} {a} {} \\{ {}} m o; list $m [dict get $o -errorcode]"));
}

test "an integer argument error cuts the value to 50 bytes, as in tclsh 8.6.16" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Tcl cuts the value of "expected integer but got ..." to 50 bytes,
    // back to the end of a character: 24 of the 2-byte characters after
    // one ASCII byte fill the 49 bytes that end on a boundary.
    try std.testing.expectEqualStrings("{expected integer but got \"kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk\"} {TCL VALUE NUMBER}", try evalStr(&it, "catch {format %d [string repeat k 150]} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{expected integer but got \"a\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\"} {TCL VALUE NUMBER}", try evalStr(&it, "catch {format %d a[string repeat \\u00e9 59]} m o; list $m [dict get $o -errorcode]"));
}

test "an alias keeps its token through a rename, a hide, and a new alias of the same name" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The results are those of tclsh 8.6.14.
    const cases = [_][2][]const u8{
        .{ "interp alias {} a {} list 1; interp alias {} a {} list 2; list [a] [interp alias {} a] [interp aliases]", "2 {list 2} a" },
        .{ "rename a b; list [interp alias {} a] [catch {interp alias {} b}]", "{list 2} 0" },
        .{ "interp alias {} a {} list 3; lsort [interp aliases]", "::a a" },
        .{ "interp alias {} a {}; list [a] [catch {b}]", "3 1" },
        .{ "interp alias {} ::a {}; list [catch {a}] [interp aliases]", "1 {}" },
        .{ "interp create k; interp alias k x {} list h; interp hide k x; list [interp alias k x] [k aliases]", "{list h} x" },
        .{ "interp expose k x y; list [interp alias k x] [k eval y]", "{list h} h" },
        .{ "interp alias k x {}; list [k aliases] [catch {k eval y}]", "{} 1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "the delete of a command with no import costs the same in a large interpreter, and an import still goes with its origin" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000_000;
    // The compute units of one script: the search for imports counted one
    // unit for each few commands of the interpreter.
    const cost = struct {
        fn of(x: *tcl.Interp, script: []const u8) !u64 {
            const before = x.compute_limit;
            _ = try x.eval(script);
            return before - x.compute_limit;
        }
    }.of;
    const delete = "proc t {} {}; rename t {}";
    const delete_in_ns = "proc ::work::t {} {}; rename ::work::t {}";
    _ = try it.eval("namespace eval ::work {}");
    _ = try cost(&it, delete);
    const small = try cost(&it, delete);
    const small_ns = try cost(&it, delete_in_ns);
    _ = try it.eval("for {set i 0} {$i < 20000} {incr i} {proc p$i {} {}}");
    try std.testing.expectEqual(small, try cost(&it, delete));
    try std.testing.expectEqual(small_ns, try cost(&it, delete_in_ns));
    // A command with an import: the import goes with its origin, also the
    // import of the import, and the origin of another import stays.
    try std.testing.expectEqualStrings("1 1 1 | 0 0 0 | 7", try it.str(try it.eval(
        \\namespace eval ::a {namespace export f g; proc f {} {return 6}; proc g {} {return 7}}
        \\namespace eval ::b {namespace import ::a::f ::a::g; namespace export f}
        \\namespace eval ::c {namespace import ::b::f}
        \\set have [list [llength [info commands ::a::f]] [llength [info commands ::b::f]] [llength [info commands ::c::f]]]
        \\rename ::a::f {}
        \\list {*}$have | [llength [info commands ::a::f]] [llength [info commands ::b::f]] [llength [info commands ::c::f]] | [::b::g]
    )));
    // The delete of a command that had an import one time still works, and
    // a command made anew under an imported name takes the imports with it.
    try std.testing.expectEqualStrings("8 0", try it.str(try it.eval(
        \\proc ::a::g {} {return 8}
        \\set r [::b::g]
        \\rename ::a::g {}
        \\list $r [llength [info commands ::b::g]]
    )));
}

test "a command that a trace of its rename deletes is gone under its old name too" {
    // While the traces run, the command has both names. `site` keeps what it
    // found for `old`, so a name left behind would run on.
    try expectAs(.v8_6, "", &.{.{
        \\proc old {} {return hi}
        \\proc site {} {old}
        \\proc tr {o n op} {rename ::nu {}; lappend ::r [catch site m] $m}
        \\trace add command old rename tr
        \\set r [list [site]]
        \\rename old nu
        \\lappend r [catch site m] $m [info commands old] [info commands nu]
        ,
        "hi 1 {invalid command name \"old\"} 1 {invalid command name \"old\"} {} {}",
    }});
}

test "a proc made in the trace of a rename takes the new name, and the old name goes" {
    try expectAs(.v8_6, "", &.{.{
        \\proc old {} {return hi}
        \\proc tr {o n op} {proc nu {} {return new}}
        \\trace add command old rename tr
        \\rename old nu
        \\list [catch old m] $m [catch nu m] $m [info commands old]
        ,
        "1 {invalid command name \"old\"} 0 new {}",
    }});
}

test "an ensemble is in the namespace index also when its command makes the index (#2696)" {
    // The index is made when the tables reach 1,024 entries. The map of
    // `string` adds more than 100 commands, so one of these counts of
    // procs makes the index while they go in.
    var procs: usize = 400;
    while (procs <= 1000) : (procs += 50) {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        const script = try std.fmt.allocPrint(std.testing.allocator,
            \\for {{set i 0}} {{$i < {d}}} {{incr i}} {{proc p$i {{}} {{}}}}
            \\namespace ensemble configure string -map [namespace ensemble configure string -map]
            \\namespace eval gone::k {{}}
            \\namespace delete gone
            \\string length abc
        , .{procs});
        defer std.testing.allocator.free(script);
        try std.testing.expectEqualStrings("3", try evalStr(&it, script));
    }
}

test "a proc made in the trace of a rename takes the imports, and the old name goes" {
    try expectAs(.v8_6, "", &.{.{
        \\namespace eval A {namespace export old; proc old {} {return 5}}
        \\namespace eval B {namespace export old; namespace import ::A::old}
        \\namespace eval C {namespace import ::B::old}
        \\proc tr {o n op} {proc $n {} {return 7}}
        \\trace add command ::A::old rename tr
        \\proc call {} {::A::old}
        \\call
        \\rename ::A::old ::A::nu
        \\list [info commands ::A::*] [catch call m] $m [::A::nu] [::B::old] [::C::old]
        ,
        "::A::nu 1 {invalid command name \"::A::old\"} 7 7 7",
    }});
}
