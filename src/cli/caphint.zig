//! The hint of the `ztcl` program for a command of a capability that is off
//! (ztcl#1122). A script that calls such a command gets the message of
//! Tcl, `invalid command name "thread::create"`, and the `ztcl` program adds one
//! line to its report:
//!
//!     invalid command name "thread::create"
//!       thread::create needs the capability thread: start with --allow thread
//!
//! The message of the error stays the one of Tcl, so `catch` and the test
//! suites see no change, and the library has no hint.
//!
//! A library package of the build that needs the full capability
//! `package` gets a line of the same kind (ztcl#1314):
//!
//!     can't find package http
//!       the package http is built in; turn on the capability with --allow package
//!
//! `hint` finds the capability with interpreters of its own: one for each
//! capability, with only that one on, and a look for the command. So the
//! hint follows the commands that each capability registers in this build
//! and on this system, with no list to keep. It runs only after the error
//! of a script, when the `ztcl` program ends.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const tcllib = @import("../tcllib.zig");
const Capability = tcl.interp.Capability;

/// The name of the command of a message `invalid command name "NAME"`,
/// or null for another message.
pub fn commandOf(msg: []const u8) ?[]const u8 {
    const head = "invalid command name \"";
    if (!std.mem.startsWith(u8, msg, head) or !std.mem.endsWith(u8, msg, "\"")) return null;
    const name = msg[head.len .. msg.len - 1];
    return if (name.len == 0) null else name;
}

/// The name of the package of a message `can't find package NAME`, or
/// of the form with a version after the name, or null for another
/// message.
pub fn packageOf(msg: []const u8) ?[]const u8 {
    const head = "can't find package ";
    if (!std.mem.startsWith(u8, msg, head)) return null;
    const rest = msg[head.len..];
    const end = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
    return if (end == 0) null else rest[0..end];
}

/// The capabilities that register the command `name`, as bits, in a new
/// interpreter for each capability.
pub fn capabilitiesOf(gpa: std.mem.Allocator, name: []const u8) u64 {
    var bits: u64 = 0;
    inline for (@typeInfo(Capability).@"enum".field_values) |v| {
        var it: tcl.Interp = undefined;
        if (it.init(gpa)) |_| {
            defer it.deinit();
            // `clock` is on by default: each probe starts with none.
            it.deny(@backingInt(Capability.clock)) catch {};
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

/// The line of the hint for a library package of this build that the
/// full capability `package` adds, or null. `capabilities` is the set of
/// the interpreter that gave the error.
pub fn packageHint(a: std.mem.Allocator, msg: []const u8, capabilities: u64) !?[]u8 {
    if (capabilities & @backingInt(Capability.package) != 0) return null;
    const name = packageOf(msg) orelse return null;
    for (tcllib.table) |lib| {
        if (std.mem.eql(u8, lib.name, name)) {
            return try std.fmt.allocPrint(a, "  the package {s} is built in; turn on the capability with --allow package", .{name});
        }
    }
    return null;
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
    try base.deny(@backingInt(tcl.interp.Capability.clock));
    defer base.deinit();
    var covered: usize = 0;
    inline for (@typeInfo(Capability).@"enum".field_names, @typeInfo(Capability).@"enum".field_values) |n, v| {
        var it: tcl.Interp = undefined;
        try it.init(gpa);
        defer it.deinit();
        try it.deny(@backingInt(Capability.clock));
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

test "caphint: the name of a package that is not found" {
    try std.testing.expectEqualStrings("http", packageOf("can't find package http").?);
    try std.testing.expectEqualStrings("http", packageOf("can't find package http 2.9.8").?);
    try std.testing.expectEqualStrings("http", packageOf("can't find package http exactly 2.9.8").?);
    try std.testing.expect(packageOf("can't find package ") == null);
    try std.testing.expect(packageOf("invalid command name \"http\"") == null);
}

test "caphint: a library package that needs the capability package" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const off: u32 = 0;
    const on = @backingInt(Capability.package);
    const line = (try packageHint(a, "can't find package http", off)).?;
    try std.testing.expectEqualStrings("  the package http is built in; turn on the capability with --allow package", line);
    // The capability is on, or the build has no such package.
    try std.testing.expect(try packageHint(a, "can't find package http", on) == null);
    try std.testing.expect(try packageHint(a, "can't find package no_such_package", off) == null);
    try std.testing.expect(try packageHint(a, "invalid command name \"http\"", off) == null);
}
