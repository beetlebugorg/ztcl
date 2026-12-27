//! The tests of fonts with CFF outlines in `ztcl::pdf` and
//! `ztcl::typeset`: the font in the file, its text and its outlines, and
//! the compute limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const Interp = interp.Interp;

/// The result of `script`, or the message and the `-errorcode` of its
/// error as `message | code`.
fn outcome(it: *Interp, script: []const u8) ![]const u8 {
    try it.setVar("script", .{ .str = script });
    return it.str(try it.eval("if {[catch $script m o]} {set m \"$m | [dict get $o -errorcode]\"}; set m"));
}

/// An interpreter with `ztcl::pdf` and the files of the host.
fn testInterp(it: *Interp) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels) | @backingInt(interp.Capability.file));
    try @import("../fsroot.zig").setHost(it);
    _ = try it.eval("package require ztcl::pdf");
}

test "ztcl::pdf: font takes a font with CFF outlines (#1561)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // Only the first font has pair kerning and a ligature: A and a are 80
    // units closer, and f and i are one glyph.
    for ([_][]const u8{ "cff-test", "cff-cid-test" }, [_][]const u8{ "10.2 5.6", "11.0 5.8" }) |name, widths| {
        try it.setVar("name", .{ .str = name });
        _ = try it.eval(
            \\set fh [open src/typeset/data/$name.otf rb]; set otf [read $fh]; close $fh
            \\set c [ztcl::pdf create]
            \\ztcl::pdf page $c
            \\set cf [ztcl::pdf font $c $otf]
            \\ztcl::pdf text $c 0 $cf 10 72 700 "Aa fi \u00c1"
            \\set r [ztcl::pdf open [ztcl::pdf bytes $c]]
            \\set path {Root Pages Kids 0 Resources Font F0}
        );
        try std.testing.expectEqualStrings("Aa fi \u{c1}", try outcome(&it, "ztcl::pdf extract $r 1"));
        try std.testing.expectEqualStrings("Type0 CIDFontType0 CIDFontType0C", try outcome(&it, "list [ztcl::pdf get $r [list {*}$path Subtype] -plain 1] [ztcl::pdf get $r [list {*}$path DescendantFonts 0 Subtype] -plain 1] [ztcl::pdf get $r [list {*}$path DescendantFonts 0 FontDescriptor FontFile3 Subtype] -plain 1]"));
        try std.testing.expectEqualStrings(widths, try outcome(&it, "list [format %.1f [ztcl::pdf measure $c $cf 10 Aa]] [format %.1f [ztcl::pdf measure $c $cf 10 fi]]"));
        // The reader draws the glyph of the embedded program.
        try std.testing.expectEqualStrings("M 72 700 L 75 707 L 78 700 Z M 74 701 L 75 704 L 76 701 Z", try outcome(&it, "dict get [lindex [dict get [ztcl::pdf display $r 1] items] 0] path"));
        try std.testing.expectEqualStrings("Ztcl CFF Test 9", try outcome(&it, "package require ztcl::typeset; set m [ztcl::typeset font metrics [ztcl::typeset font load $otf] 10]; string cat [dict get $m family] { } [dict get $m glyphs]"));
    }
}

test "ztcl::pdf: the work on a font with CFF outlines ends at the compute limit, and a catch does not stop the error (#1561)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\set fh [open src/typeset/data/cff-test.otf rb]; set otf [read $fh]; close $fh
        \\set c [ztcl::pdf create]; ztcl::pdf page $c
        \\set cf [ztcl::pdf font $c $otf]
        \\ztcl::pdf text $c 0 $cf 10 72 700 "Aa fi"
        \\set size [string length [ztcl::pdf bytes $c]]
    );
    // A write in a `catch`, as the last command of a script.
    const write = "catch {ztcl::pdf bytes $c}";
    it.compute_limit = 1000;
    try std.testing.expectEqualStrings("0", try it.str(try it.eval(write)));
    const cost = 1000 - it.compute_limit;
    // The two commands cost 2 units, and the bytes of the file 1 unit for
    // each 4,096. The other units are those of the font: its tables and
    // the operators of its charstrings.
    const of_file: u64 = @intCast(@divTrunc((try it.eval("set size")).asInt().?, 4096));
    try std.testing.expect(cost > 2 + of_file + 2);
    // One unit less for the font ends its work. The error passes the
    // `catch`, and the work took each unit.
    const short = cost - of_file - 1;
    it.compute_limit = short;
    try std.testing.expectError(error.TclError, it.eval(write));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    try std.testing.expectEqual(@as(u64, 0), it.compute_limit);
    // A loop of 60 writes ends in the first one. The 2 units more are for
    // the commands of the loop before the write.
    it.compute_limit = short + 2;
    try std.testing.expectError(error.TclError, it.eval("for {set i 0} {$i < 60} {incr i} {catch {ztcl::pdf bytes $c}}"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    it.compute_limit = 1000;
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("set i")));

    // `font` reads the tables of the font, and they count there also.
    const load = "catch {ztcl::pdf font $c2 $otf}";
    _ = try it.eval("set c2 [ztcl::pdf create]");
    it.compute_limit = 1000;
    try std.testing.expectEqualStrings("0", try it.str(try it.eval(load)));
    const font_cost = 1000 - it.compute_limit;
    try std.testing.expect(font_cost > 2);
    it.compute_limit = font_cost - 1;
    try std.testing.expectError(error.TclError, it.eval(load));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    try std.testing.expectEqual(@as(u64, 0), it.compute_limit);
}

test "ztcl::pdf: the work on a font with CFF outlines ends at a command limit of interp limit (#1561)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const Cap = interp.Capability;
    try it.allow(@backingInt(Cap.channels) | @backingInt(Cap.file) | @backingInt(Cap.interp));
    try @import("../fsroot.zig").setHost(&it);
    // In the child, the two commands of the write cost 2 units, and the
    // font costs 4. With 5 units, the work on the font ends at the limit
    // of the child: its callback runs, and the error of the limit passes
    // the `catch` of the child. A callback that gives units makes the
    // error a plain one, and the next write works.
    try std.testing.expectEqualStrings("0 0 {} 0 1 {command count limit exceeded} {TCL LIMIT COMMANDS} 1 {compute limit reached} 1 1", try outcome(&it,
        \\set fh [open src/typeset/data/cff-test.otf rb]; set otf [read $fh]; close $fh
        \\# Makes the child `k` with a document, and gives its count of units.
        \\proc child {} {
        \\    interp create k
        \\    k eval {package require ztcl::pdf}
        \\    k eval [list set otf $::otf]
        \\    k eval {
        \\        set c [ztcl::pdf create]; ztcl::pdf page $c
        \\        set cf [ztcl::pdf font $c $otf]
        \\        ztcl::pdf text $c 0 $cf 10 72 700 "Aa fi"
        \\    }
        \\    return [k eval {info cmdcount}]
        \\}
        \\set out {}
        \\foreach units {6 5} {
        \\    set calls 0
        \\    interp limit k commands -value [expr {[child] + $units}] -command {incr calls}
        \\    lappend out [catch {k eval {catch {ztcl::pdf bytes $c}}} m o] $m [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : {}}] $calls
        \\    interp delete k
        \\}
        \\set calls 0
        \\interp limit k commands -value [expr {[child] + 5}] -command {interp limit k commands -value 1000000; incr calls}
        \\lappend out [k eval {catch {ztcl::pdf bytes $c} m; set m}] $calls [k eval {expr {[string length [ztcl::pdf bytes $c]] > 2000}}]
        \\set out
    ));
}
