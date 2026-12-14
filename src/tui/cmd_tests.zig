//! Tests of `tui::` (`cmd.zig`) on the test backend: the capability, the
//! widgets and the packer, the focus and the keys, the bindings, the
//! mouse, `winfo`, `destroy`, the options outside the subset, and the
//! errors.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const testing = std.testing;

fn host(it: *tcl.Interp) !void {
    try it.init(testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.tui));
}

fn ev(it: *tcl.Interp, script: []const u8) ![]const u8 {
    return @import("../testkit.zig").eval(it, script);
}

/// The message and the errorCode of a failing script.
fn err(it: *tcl.Interp, script: []const u8) ![]const u8 {
    const s = try std.fmt.allocPrint(it.alloc(), "list [catch {{{s}}} m o] $m [dict get $o -errorcode]", .{script});
    return ev(it, s);
}

test "tui: the commands are absent with no capability" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "tui::frame", "tui::label", "tui::button", "tui::pack", "tui::bind", "tui::send", "tui::snapshot" }) |n| {
        try testing.expect(it.findCommand(n) == null);
    }
}

test "tui: labels, a frame, and buttons packed into the cells" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expectEqualStrings("", try ev(&it,
        \\tui::configure -size {30 7}
        \\tui::label .title -text "Backups" -style bold
        \\tui::frame .box -borderwidth 1
        \\tui::label .box.l -text "3 jobs" -anchor w
        \\tui::button .run -text Run -command {set ::ran 1}
        \\tui::button .stop -text Stop
        \\tui::pack .title -side top
        \\tui::pack .box -side top -fill both -expand 1
        \\tui::pack .box.l -side top -fill x
        \\tui::pack .run .stop -side left -padx 1c
        \\tui::focus .run
    ));
    try testing.expectEqualStrings(
        \\           Backups
        \\╭────────────────────────────╮
        \\│3 jobs                      │
        \\│                            │
        \\│                            │
        \\╰────────────────────────────╯
        \\ ▶ Run ◀  [ Stop ]
        \\
    , try ev(&it, "tui::snapshot"));
    try testing.expectEqualStrings("7x1+1+6", try ev(&it, "tui::winfo geometry .run"));
    try testing.expectEqualStrings(".title .box .run .stop", try ev(&it, "tui::winfo children ."));
    try testing.expectEqualStrings("Button 1 0", try ev(&it, "list [tui::winfo class .run] [tui::winfo exists .run] [tui::winfo exists .nope]"));
    try testing.expect(std.mem.startsWith(u8, try ev(&it, "tui::snapshot -svg -theme light"), "<svg xmlns="));
}

test "tui: Tab moves the focus, and Return and a click invoke a button" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try ev(&it,
        \\set ::log {}
        \\tui::button .a -text A -command {lappend ::log a}
        \\tui::button .b -text B -command {lappend ::log b} -state disabled
        \\tui::button .c -text C -command {lappend ::log c}
        \\tui::pack .a .b .c -side left
    );
    try testing.expectEqualStrings(".a", try ev(&it, "tui::send Tab; tui::focus"));
    // A disabled button takes no focus.
    try testing.expectEqualStrings(".c", try ev(&it, "tui::send Tab; tui::focus"));
    try testing.expectEqualStrings(".a", try ev(&it, "tui::send Tab; tui::focus"));
    try testing.expectEqualStrings(".c", try ev(&it, "tui::send Shift-Tab; tui::focus"));
    try testing.expectEqualStrings("c a", try ev(&it, "tui::send {Return}; tui::focus .a; tui::send space; set ::log"));
    // A click on C invokes it and gives it the focus.
    try testing.expectEqualStrings("c a c .c", try ev(&it, "tui::click [expr {[tui::winfo x .c] + 1}] [tui::winfo y .c]; list {*}$::log [tui::focus]"));
    try testing.expectEqualStrings("c a c c", try ev(&it, ".c invoke; set ::log"));
}

test "tui: bindings with % fields, the order of the tags, and break" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try ev(&it,
        \\set ::log {}
        \\tui::button .b -text B -command {lappend ::log cmd}
        \\tui::pack .b
        \\tui::focus .b
        \\tui::bind .b <Key> {lappend ::log w:%K}
        \\tui::bind Button <Key-x> {lappend ::log class:%W}
        \\tui::bind all <Control-q> {lappend ::log quit}
        \\tui::bind .b <Return> {lappend ::log mine; break}
    );
    // <Return> of the widget breaks: no class behavior, no `all`.
    try testing.expectEqualStrings("mine", try ev(&it, "tui::send Return; set ::log"));
    // <Key> of the widget, then the class binding of x.
    try testing.expectEqualStrings("mine w:x class:.b", try ev(&it, "tui::send x; set ::log"));
    try testing.expectEqualStrings("mine w:x class:.b quit", try ev(&it, "tui::send Control-q; set ::log"));
    try testing.expectEqualStrings("<Key> <Return>", try ev(&it, "lsort [tui::bind .b]"));
    try testing.expectEqualStrings("lappend ::log mine; break", try ev(&it, "tui::bind .b <Return>"));
    // A click gives the cell in the widget.
    _ = try ev(&it, "tui::bind .b <Button-1> {lappend ::log at:%x,%y; break}");
    try testing.expect(std.mem.endsWith(u8, try ev(&it, "tui::click [expr {[tui::winfo x .b] + 2}] [tui::winfo y .b]; set ::log"), "at:2,0"));
    // An empty script removes a binding.
    try testing.expectEqualStrings("<Button-1> <Key>", try ev(&it, "tui::bind .b <Return> {}; lsort [tui::bind .b]"));
}

test "tui: configure, cget, a text variable, and destroy" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try ev(&it,
        \\tui::configure -size {20 3}
        \\set ::status ready
        \\tui::label .s -textvariable ::status -anchor w
        \\tui::pack .s -fill x
    );
    try testing.expectEqualStrings("ready", try ev(&it, "string trim [tui::snapshot]"));
    try testing.expectEqualStrings("busy", try ev(&it, "set ::status busy; string trim [tui::snapshot]"));
    try testing.expectEqualStrings("-anchor anchor Anchor {} w", try ev(&it, ".s configure -anchor"));
    try testing.expectEqualStrings("#ff0000", try ev(&it, ".s configure -foreground red; .s cget -fg"));
    // An option that only changes the look in Tk has no effect.
    try testing.expectEqualStrings("", try ev(&it, ".s configure -font {Helvetica 12} -relief raised; .s cget -font"));
    try testing.expectEqualStrings("0 1 {invalid command name \".s\"}", try ev(&it, "tui::destroy .s; list [tui::winfo exists .s] [catch {.s cget -text} m] $m"));
}

test "tui: the errors of a path, an option, and the terminal subset" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expectEqualStrings("1 {bad window path name \".a\"} {TK LOOKUP WINDOW .a}", try err(&it, "tui::label .a.b"));
    try testing.expectEqualStrings("1 {unknown option \"-bogus\"} {TK LOOKUP OPTION -bogus}", try err(&it, "tui::label .x -bogus 1"));
    try testing.expectEqualStrings("0", try ev(&it, "tui::winfo exists .x"));
    try testing.expectEqualStrings("1 {tui: the option -image of label is not in the terminal subset} {ZTCL TUI SUBSET -image}", try err(&it, "tui::label .y -image logo"));
    _ = try ev(&it, "tui::label .l");
    try testing.expectEqualStrings("1 {window name \"l\" already exists in parent} {TK LOOKUP WINDOW}", try err(&it, "tui::label .l"));
    try testing.expectEqualStrings("1 {bad side \"up\": must be top, bottom, left, or right} {TCL LOOKUP INDEX side}", try err(&it, "tui::pack .l -side up"));
    try testing.expectEqualStrings("1 {bad event type or keysym \"<Nope\"} {TK EVENT}", try err(&it, "tui::bind .l <Nope {}"));
    try testing.expectEqualStrings("1 {unknown color name \"chartreuse9\"} {TK LOOKUP COLOR}", try err(&it, ".l configure -bg chartreuse9"));
}

test "tui: wide and combined clusters keep the columns of a frame (ztcl#2423)" {
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expectEqualStrings("", try ev(&it,
        \\tui::configure -size {12 5}
        \\tui::frame .f -borderwidth 1
        \\tui::pack .f -fill both -expand 1
        \\tui::label .f.a -text "日本語" -anchor w
        \\tui::label .f.b -text "e\u0301 👍🏽!" -anchor w
        \\tui::pack .f.a .f.b -side top -fill x
    ));
    try testing.expectEqualStrings(
        \\╭──────────╮
        \\│日本語    │
        \\│é 👍🏽!     │
        \\│          │
        \\╰──────────╯
        \\
    , try ev(&it, "tui::snapshot"));
}
