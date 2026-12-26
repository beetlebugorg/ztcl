//! The tests of ztcl::keys: the events of the decoder as dicts, a
//! sequence in two `feed` calls, `flush`, a paste, the errors, and the
//! end of a decoder. `decoder.zig` has the table of the sequences.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");

/// Runs `script` with the decoder `d`. `k BYTES` gives a short form of
/// each event of a feed.
fn eval(script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.compute_limit = 50_000_000;
    _ = try it.eval(
        \\package require ztcl::keys
        \\set d [ztcl::keys new]
        \\proc k {bytes} {
        \\    lmap e [$::d feed $bytes] {
        \\        if {[dict get $e type] ne "key"} {set e} else {
        \\            list {*}[dict get $e mods] [dict get $e keysym] [dict get $e char]
        \\        }
        \\    }
        \\}
    );
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{@errorName(e)});
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}|{s}", .{ try it.str(it.result), try it.str(it.err.code) });
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

test "ztcl::keys: the events of a feed" {
    try eval("$d feed a", "{type key keysym a char a mods {}}");
    try eval("k {aB %}", "{a a} {Shift B B} {space { }} {percent %}");
    try eval("k \\x01\\x00\\x1f\\r\\t\\x7f", "{Control a {}} {Control space {}} {Control underscore {}} {Return {}} {Tab {}} {BackSpace {}}");
    try eval("k \"\\x1bx\\x1b\\[Z\\x1b\\[5~\\x1b\\[1;5C\\x1bOP\\x1b\\[24~\"", "{Alt x {}} {Shift Tab {}} {Prior {}} {Control Right {}} {F1 {}} {F12 {}}");
    try eval("k \"\\x1b\\[97;5u\\x1b\\[27;5;97~\\x1b\\[97;6u\\x1b\\[97;9u\"", "{Control a {}} {Control a {}} {Shift Control A {}} {Meta a {}}");
    try eval("k \\xc3\\xa9\\xe4\\xb8\\xad", "{eacute \u{e9}} {\u{4e2d} \u{4e2d}}");
    // One U+FFFD for each bad byte.
    try eval("k \\xff\\xe4a", "{\u{fffd} \u{fffd}} {\u{fffd} \u{fffd}} {a a}");
    try eval("$d feed \"\\x1b\\[<20;200;50M\"", "{type mouse action press button 1 x 200 y 50 mods {Shift Control}}");
    try eval("$d feed \"\\x1b\\[I\\x1b\\[O\\x1b\\[48;24;80;0;0t\"", "{type focus state in} {type focus state out} {type resize cols 80 rows 24}");
    try eval("$d feed {}", "");
}

test "ztcl::keys: split sequences and flush" {
    try eval("list [k \\x1b] [$d flush]", "{} {{type key keysym Escape char {} mods {}}}");
    try eval("list [k \\x1b] [k \\[] [k A]", "{} {} {{Up {}}}");
    // Escape, a pause, then `[`.
    try eval("k \\x1b; $d flush; k \\[", "{bracketleft {[}}");
    try eval("list [k \\xe4] [$d flush] [k \\xb8] [k \\xad]", "{} {} {} {{\u{4e2d} \u{4e2d}}}");
    try eval("k \"\\x1b\\[1;5\"; list [$d flush] [k x]", "{} {{x x}}");
    try eval("k \"\\x1b\\[1;\\x1b\\[Bx\"", "{Down {}} {x x}");
}

test "ztcl::keys: a bracketed paste" {
    try eval("$d feed \"\\x1b\\[200~a\\rb\\x1b\\[A\\xc3\\xa9\\xff\\x1b\\[201~\"", "{type paste text {a\rb\x1b[A\u{e9}\u{fffd}}}");
    try eval("list [$d feed \"\\x1b\\[200~ab\"] [$d flush] [$d feed \"c\\x1b\\[20\"] [$d feed 1~x]", "{} {} {} {{type paste text abc} {type key keysym x char x mods {}}}");
    // A large paste in small parts, with work in line with its size.
    try eval(
        \\$d feed "\x1b\[200~"
        \\for {set i 0} {$i < 5000} {incr i} {$d feed [string repeat x 100]}
        \\set e [$d feed "\x1b\[201~"]
        \\list [llength $e] [string length [dict get [lindex $e 0] text]]
    , "1 500000");
}

test "ztcl::keys: errors, rename, delete, and children" {
    try eval("ztcl::keys new x", "!wrong # args: should be \"ztcl::keys new\"|TCL WRONGARGS");
    try eval("$d", "!wrong # args: should be \"DECODER feed|flush|delete ?bytes?\"|TCL WRONGARGS");
    try eval("$d feed", "!wrong # args: should be \"DECODER feed bytes\"|TCL WRONGARGS");
    try eval("$d flush x", "!wrong # args: should be \"DECODER flush\"|TCL WRONGARGS");
    try eval("$d {a b}", "!unknown subcommand \"a b\": must be delete, feed, or flush|TCL LOOKUP SUBCOMMAND {a b}");
    try eval("$d feed \\u4e2d", "!the bytes have a character above U+00FF: read the terminal with -translation binary|ZT KEYS BYTES");
    try eval("rename $d ::k2; ::k2 feed a; ::k2 delete; info commands ::k2", "");
    try eval("$d feed \\x1b; $d delete; list [catch {$d flush}] [info commands $d]", "1 {}");
    try eval("rename $d ::foo; interp hide {} foo; oo::class create K; K create foo; dict get [lindex [interp invokehidden {} foo feed c] 0] keysym", "c");
    try eval("set e [ztcl::keys new]; namespace delete ::ztcl::keys; info commands $e", "");
}
