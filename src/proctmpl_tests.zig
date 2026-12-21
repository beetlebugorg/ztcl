//! Tests of the templates of procs (`proctmpl.zig`): a child that uses a
//! template behaves as with a proc of its own, and its memory count does
//! not depend on what its siblings defined.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const tcl = @import("ztcl.zig");

const lib =
    \\namespace eval ::lib {}
    \\proc ::lib::add {a {b 2} args} {
    \\    # a comment
    \\    return [expr {$a + $b + [llength $args]}]
    \\}
    \\proc ::lib::where {} {dict get [info frame 0] line}
    \\proc top {x} {return "top $x"}
;

fn start(it: *tcl.Interp) !void {
    try it.init(std.testing.allocator);
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("set ::lib {" ++ lib ++ "}");
}

fn expect(it: *tcl.Interp, script: []const u8, want: []const u8) !void {
    const got = it.eval(script) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch ""});
        return e;
    };
    try std.testing.expectEqualStrings(want, try it.str(got));
}

fn child(it: *tcl.Interp, name: []const u8) !*tcl.Interp {
    return @import("child.zig").resolve(it, .{ .str = name });
}

test "two children share the template of a proc, and each runs it" {
    var it: tcl.Interp = undefined;
    try start(&it);
    defer it.deinit();
    try expect(&it, "interp create a; interp create b; a eval $::lib; b eval $::lib; list [a eval {lib::add 1}] [b eval {lib::add 1 5 x y}]", "3 8");
    const a = try child(&it, "a");
    const b = try child(&it, "b");
    // Before a call both point at one template; a call makes a copy.
    const pa = a.findCommand("::top").?.impl.proc;
    try std.testing.expect(pa.template);
    try std.testing.expect(pa == b.findCommand("::top").?.impl.proc);
    try expect(&it, "a eval {top 1}", "top 1");
    try std.testing.expect(!a.findCommand("::top").?.impl.proc.template);
    try std.testing.expect(b.findCommand("::top").?.impl.proc.template);
}

test "info body, args, and default of a template are those of the proc" {
    var it: tcl.Interp = undefined;
    try start(&it);
    defer it.deinit();
    _ = try it.eval("set want [interp create w]; w eval $::lib; interp create a; a eval $::lib");
    for ([_][]const u8{ "info body ::lib::add", "info args ::lib::add", "list [info default ::lib::add b v] $v", "info procs ::lib::*" }) |q| {
        const w = try std.testing.allocator.dupe(u8, try it.str(try it.eval(try std.fmt.allocPrint(it.alloc(), "w eval {{{s}}}", .{q}))));
        defer std.testing.allocator.free(w);
        try expect(&it, try std.fmt.allocPrint(it.alloc(), "a eval {{{s}}}", .{q}), w);
    }
}

test "a redefine, a rename, or a trace in one interp reaches no other" {
    var it: tcl.Interp = undefined;
    try start(&it);
    defer it.deinit();
    _ = try it.eval("interp create a; interp create b; a eval $::lib; b eval $::lib");
    // A redefine in a.
    try expect(&it, "a eval {proc top {x} {return a$x}}; list [a eval {top 1}] [b eval {top 1}]", "a1 {top 1}");
    // A rename into another namespace runs the proc there, in b only.
    try expect(&it, "b eval {namespace eval ::n {}; rename top ::n::top; ::n::top 2}", "top 2");
    try expect(&it, "b eval {namespace eval ::n {variable v 7}; proc ::lib::v {} {variable v; return $v}; rename ::lib::v ::n::v; ::n::v}", "7");
    try expect(&it, "a eval {info commands ::n::*}", "");
    // A trace of the command in b.
    try expect(&it, "b eval {set log {}; trace add execution ::lib::add enter {apply {{c op} {lappend ::log $c}}}; lib::add 1; set log}", "{lib::add 1}");
    try expect(&it, "a eval {lib::add 1}", "3");
    // The parent defines the same proc: its own, with no template.
    _ = try it.eval(lib);
    try std.testing.expect(!it.findCommand("::top").?.impl.proc.template);
    try expect(&it, "proc top {x} {return p$x}; list [top 1] [b eval {info commands top}]", "p1 {}");
    // A delete of a child leaves the template of the other.
    try expect(&it, "interp delete b; a eval {lib::add 2 2}", "4");
}

test "info frame gives the line of a command of a template" {
    var it: tcl.Interp = undefined;
    try start(&it);
    defer it.deinit();
    try expect(&it, "interp create a; interp create b; a eval $::lib; b eval $::lib; list [a eval lib::where] [b eval lib::where]", "1 1");
}

/// The memory count of child `k` after it defines the procs of `lib`,
/// with a sibling that defined them first or with none.
fn countOf(sibling: bool) !usize {
    var it: tcl.Interp = undefined;
    try start(&it);
    defer it.deinit();
    if (sibling) _ = try it.eval("interp create s; s eval $::lib");
    _ = try it.eval("interp create k");
    const k = try child(&it, "k");
    const before = k.mem_own.?.bytes;
    _ = try it.eval("k eval $::lib");
    return k.mem_own.?.bytes - before;
}

test "the memory count of a child does not depend on the procs of its siblings" {
    try std.testing.expectEqual(try countOf(false), try countOf(true));
}
