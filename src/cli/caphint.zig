//! The hint of the runner for a command of a capability that is off
//! (ztcl#1122). A script that calls such a command gets the message of
//! Tcl, `invalid command name "thread::create"`, and the runner adds one
//! line to its report:
//!
//!     invalid command name "thread::create"
//!       thread::create needs the capability thread: start with --allow thread
//!
//! The message of the error stays the one of Tcl, so `catch` and the test
//! suites see no change, and the library has no hint.
//!
//! `hint` finds the capability with interpreters of its own: one for each
//! capability, with only that one on, and a look for the command. So the
//! hint follows the commands that each capability registers in this build
//! and on this system, with no list to keep. It runs only after the error
//! of a script, when the runner ends.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const Capability = tcl.interp.Capability;

/// The name of the command of a message `invalid command name "NAME"`,
/// or null for another message.
pub fn commandOf(msg: []const u8) ?[]const u8 {
    const head = "invalid command name \"";
    if (!std.mem.startsWith(u8, msg, head) or !std.mem.endsWith(u8, msg, "\"")) return null;
    const name = msg[head.len .. msg.len - 1];
    return if (name.len == 0) null else name;
}

/// The capabilities that register the command `name`, as bits, in a new
/// interpreter for each capability.
pub fn capabilitiesOf(gpa: std.mem.Allocator, name: []const u8) u32 {
    var bits: u32 = 0;
    inline for (@typeInfo(Capability).@"enum".field_values) |v| {
        var it: tcl.Interp = undefined;
        if (it.init(gpa)) |_| {
            defer it.deinit();
            if (it.allow(v)) |_| {
                if (it.findCommand(name) != null) bits |= v;
            } else |_| {}
        } else |_| {}
    }
    return bits;
}

/// The line of the hint for the error message `msg`, or null when the
/// message is no unknown command or no capability has the command. With
/// two capabilities that have it, the line names both and the flag of the
/// first.
pub fn hint(a: std.mem.Allocator, gpa: std.mem.Allocator, msg: []const u8) !?[]u8 {
    const name = commandOf(msg) orelse return null;
    const bits = capabilitiesOf(gpa, name);
    if (bits == 0) return null;
    var names: std.ArrayList(u8) = .empty;
    var first: []const u8 = "";
    inline for (@typeInfo(Capability).@"enum".field_names, @typeInfo(Capability).@"enum".field_values) |n, v| {
        if (bits & v != 0) {
            if (names.items.len > 0) try names.appendSlice(a, " or ");
            try names.appendSlice(a, n);
            if (first.len == 0) first = n;
        }
    }
    return try std.fmt.allocPrint(a, "  {s} needs the capability {s}: start with --allow {s}", .{ name, names.items, first });
}

test "caphint: the name of an unknown command" {
    try std.testing.expectEqualStrings("thread::errorproc", commandOf("invalid command name \"thread::errorproc\"").?);
    try std.testing.expect(commandOf("can't read \"x\": no such variable") == null);
    try std.testing.expect(commandOf("invalid command name \"\"") == null);
}

test "caphint: one command of each capability that has commands" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // The commands of an interpreter with no capability.
    var base: tcl.Interp = undefined;
    try base.init(gpa);
    defer base.deinit();
    var covered: usize = 0;
    inline for (@typeInfo(Capability).@"enum".field_names, @typeInfo(Capability).@"enum".field_values) |n, v| {
        var it: tcl.Interp = undefined;
        try it.init(gpa);
        defer it.deinit();
        try it.allow(v);
        // The first command that this capability adds and that no other
        // capability adds.
        // The commands of each namespace.
        const r = try it.eval(
            \\apply {{} {
            \\  set l [info commands ::*]
            \\  set q [namespace children ::]
            \\  while {[llength $q]} {
            \\    set q [lassign $q n]
            \\    lappend l {*}[info commands ${n}::*]
            \\    lappend q {*}[namespace children $n]
            \\  }
            \\  lsort $l
            \\}}
        );
        const all = try it.list(r);
        var found: ?[]const u8 = null;
        for (all) |c| {
            const full = try it.str(c);
            const name = try a.dupe(u8, if (std.mem.startsWith(u8, full, "::")) full[2..] else full);
            if (base.findCommand(name) != null) continue;
            if (capabilitiesOf(gpa, name) != v) continue;
            found = name;
            break;
        }
        if (found) |name| {
            const msg = try std.fmt.allocPrint(a, "invalid command name \"{s}\"", .{name});
            const line = (try hint(a, gpa, msg)).?;
            const want = try std.fmt.allocPrint(a, "  {s} needs the capability {s}: start with --allow {s}", .{ name, n, n });
            try std.testing.expectEqualStrings(want, line);
            covered += 1;
        }
    }
    // thread, exec, clock, event, socket, interp, and file at least.
    try std.testing.expect(covered >= 7);
    // A command of no capability gets no hint.
    try std.testing.expect(try hint(a, gpa, "invalid command name \"no_such_command_anywhere\"") == null);
}
