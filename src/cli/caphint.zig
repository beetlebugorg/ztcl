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
//! The array `env` and the command `exit` get one too:
//!
//!     can't read "env(HOME)": no such variable
//!       env needs the capability env: start with --allow env
//!     invalid command name "exit"
//!       exit needs the option --tclsh before the script; return ends a script without it
//!
//! No capability has `exit`: `--tclsh` and `ztcl build` register it.
//!
//! A program of `ztcl build` gets the line after its trace, with the
//! option of the build. It also gets one for a path outside the program.
//! That path is the error "permission denied" when the capability is off:
//!
//!     couldn't open "access.log": permission denied
//!       a file outside the program needs the capability channels: build the program with --allow file,channels
//!
//! The line names `file` too: a program gets the paths of the host only
//! with `file` (`runPayload` of main.zig). A program with `channels` alone
//! and no `--root` gets that line as well, after the message of a missing
//! root folder:
//!
//!     the embedder gave no root folder
//!       a file outside the program needs the capability file: build the program with --allow file,channels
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
fn hint(a: std.mem.Allocator, gpa: std.mem.Allocator, msg: []const u8, from: From) !?[]u8 {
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
    return try std.fmt.allocPrint(a, "  {s} needs the capability {s}: {s} --allow {s}", .{ name, names.items, from.verb(), first });
}

/// The capability of a path outside the mounts of a program of
/// `ztcl build`, when `msg` is the error of `vfs.gate` for it and the
/// capability is off. The commands of channels start the message with
/// "couldn't", and the commands of `file` with "could not".
fn outsideOf(msg: []const u8, capabilities: u64) ?[]const u8 {
    const on = struct {
        fn f(caps: u64, c: Capability) bool {
            return caps & @backingInt(c) != 0;
        }
    }.f;
    // `channels` alone gives no path of the host to a program.
    if (std.mem.eql(u8, msg, "the embedder gave no root folder") and on(capabilities, .channels) and !on(capabilities, .file)) return "file";
    if (!std.mem.endsWith(u8, msg, "\": permission denied")) return null;
    if (std.mem.startsWith(u8, msg, "couldn't ") and !on(capabilities, .channels)) return "channels";
    if (std.mem.startsWith(u8, msg, "could not ") and !on(capabilities, .file)) return "file";
    return null;
}

/// Whether the message is the error of a read of the array `env` when
/// there is no such array. An array with no such element has another
/// message.
fn readsEnv(msg: []const u8) bool {
    const head = "can't read \"";
    if (!std.mem.startsWith(u8, msg, head) or !std.mem.endsWith(u8, msg, "\": no such variable")) return false;
    const name = msg[head.len..];
    return std.mem.startsWith(u8, name, "env(") or std.mem.startsWith(u8, name, "::env(");
}

/// The program that asks for a hint. In a script of `ztcl` with no
/// `--tclsh`, an unknown `exit` gets the option. The shell has its own
/// `exit`, and with `--tclsh` only a child interp has none.
/// A program of `ztcl build` gets the option of the build.
pub const From = enum {
    script,
    tclsh,
    shell,
    built,

    fn verb(from: From) []const u8 {
        return if (from == .built) "build the program with" else "start with";
    }
};

/// The one line of a hint for the error message `msg`, or null.
/// `capabilities` is the set of the interpreter that gave the error.
pub fn lineFor(a: std.mem.Allocator, gpa: std.mem.Allocator, msg: []const u8, capabilities: u64, from: From) ?[]const u8 {
    if (from == .script) if (commandOf(msg)) |name| if (std.mem.eql(u8, name, "exit")) {
        return "  exit needs the option --tclsh before the script; return ends a script without it";
    };
    if (capabilities & @backingInt(Capability.env) == 0 and readsEnv(msg)) {
        return std.fmt.allocPrint(a, "  env needs the capability env: {s} --allow env", .{from.verb()}) catch null;
    }
    if (from == .built) if (outsideOf(msg, capabilities)) |cap| {
        const only_file = std.mem.eql(u8, cap, "file") and capabilities & @backingInt(Capability.channels) == 0;
        const list = if (only_file) "file" else "file,channels";
        return std.fmt.allocPrint(a, "  a file outside the program needs the capability {s}: build the program with --allow {s}", .{ cap, list }) catch null;
    };
    if (hint(a, gpa, msg, from) catch null) |l| return l;
    return packageHint(a, msg, capabilities, from) catch null;
}

/// Writes the line of a hint to the standard error, when there is one.
pub fn show(line: ?[]const u8) void {
    const l = line orelse return;
    _ = tcl.sys.write(2, l);
    _ = tcl.sys.write(2, "\n");
}

/// The line of the hint for a library package of this build that the
/// full capability `package` adds, or null. `capabilities` is the set of
/// the interpreter that gave the error.
fn packageHint(a: std.mem.Allocator, msg: []const u8, capabilities: u64, from: From) !?[]u8 {
    const name = packageOf(msg) orelse return null;
    if (std.mem.eql(u8, name, "msgcat") and capabilities & @backingInt(Capability.clock) == 0) {
        return try std.fmt.allocPrint(a, "  the package msgcat needs the capability clock: {s} --allow clock", .{from.verb()});
    }
    if (capabilities & @backingInt(Capability.package) != 0) return null;
    for (tcllib.table) |lib| {
        if (std.mem.eql(u8, lib.name, name)) {
            const how = if (from == .built) "build the program" else "turn on the capability";
            return try std.fmt.allocPrint(a, "  the package {s} is built in; {s} with --allow package", .{ name, how });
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
            const line = (try hint(a, gpa, msg, .script)).?;
            const want = try std.fmt.allocPrint(a, "  {s} needs the capability {s}: start with --allow {s}", .{ name, n, n });
            try std.testing.expectEqualStrings(want, line);
            covered += 1;
        }
    }
    // thread, exec, clock, event, socket, interp, and file at least.
    try std.testing.expect(covered >= 7);
    // A command of no capability gets no hint.
    try std.testing.expect(try hint(a, gpa, "invalid command name \"no_such_command_anywhere\"", .script) == null);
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
    const line = (try packageHint(a, "can't find package http", off, .script)).?;
    try std.testing.expectEqualStrings("  the package http is built in; turn on the capability with --allow package", line);
    // msgcat comes with the clock, also when `package` is on.
    try std.testing.expectEqualStrings("  the package msgcat needs the capability clock: start with --allow clock", (try packageHint(a, "can't find package msgcat", on, .script)).?);
    try std.testing.expect(try packageHint(a, "can't find package msgcat", @backingInt(Capability.clock), .script) == null);
    // The capability is on, or the build has no such package.
    try std.testing.expect(try packageHint(a, "can't find package http", on, .script) == null);
    try std.testing.expect(try packageHint(a, "can't find package no_such_package", off, .script) == null);
    try std.testing.expect(try packageHint(a, "invalid command name \"http\"", off, .script) == null);
}

test "caphint: the array env and the command exit" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const on = @backingInt(Capability.env);
    const env = "  env needs the capability env: start with --allow env";
    try std.testing.expectEqualStrings(env, lineFor(a, gpa, "can't read \"env(HOME)\": no such variable", 0, .script).?);
    try std.testing.expectEqualStrings(env, lineFor(a, gpa, "can't read \"::env(HOME)\": no such variable", 0, .shell).?);
    // The capability is on, the array is there, or it is another variable.
    try std.testing.expect(lineFor(a, gpa, "can't read \"env(HOME)\": no such variable", on, .script) == null);
    try std.testing.expect(lineFor(a, gpa, "can't read \"env(HOME)\": no such element in array", 0, .script) == null);
    try std.testing.expect(lineFor(a, gpa, "can't read \"envoy(x)\": no such variable", 0, .script) == null);
    const exit = "invalid command name \"exit\"";
    try std.testing.expect(std.mem.indexOf(u8, lineFor(a, gpa, exit, 0, .script).?, "--tclsh") != null);
    try std.testing.expect(lineFor(a, gpa, exit, 0, .tclsh) == null);
    try std.testing.expect(lineFor(a, gpa, exit, 0, .shell) == null);
    // The hints of a command and of a package come through the same function.
    try std.testing.expectEqualStrings("  exec needs the capability exec: start with --allow exec", lineFor(a, gpa, "invalid command name \"exec\"", 0, .script).?);
    try std.testing.expect(lineFor(a, gpa, "can't find package http", 0, .tclsh) != null);
    // A program of ztcl build gets the option of the build.
    try std.testing.expectEqualStrings("  exec needs the capability exec: build the program with --allow exec", lineFor(a, gpa, "invalid command name \"exec\"", 0, .built).?);
    const denied = "couldn't open \"access.log\": permission denied";
    try std.testing.expectEqualStrings("  a file outside the program needs the capability channels: build the program with --allow file,channels", lineFor(a, gpa, denied, 0, .built).?);
    try std.testing.expect(std.mem.endsWith(u8, lineFor(a, gpa, "could not read \"x\": permission denied", 0, .built).?, "--allow file"));
    // `channels` alone: no path of the host, and the error has no path.
    const no_root = "the embedder gave no root folder";
    const chans = @backingInt(Capability.channels);
    try std.testing.expectEqualStrings("  a file outside the program needs the capability file: build the program with --allow file,channels", lineFor(a, gpa, no_root, chans, .built).?);
    try std.testing.expect(lineFor(a, gpa, no_root, chans | @backingInt(Capability.file), .built) == null);
    try std.testing.expect(lineFor(a, gpa, no_root, chans, .script) == null);
    // The capability is on, so the system gave the error. A script of ztcl has host paths.
    try std.testing.expect(lineFor(a, gpa, denied, @backingInt(Capability.channels), .built) == null);
    try std.testing.expect(lineFor(a, gpa, denied, 0, .script) == null);
    try std.testing.expect(lineFor(a, gpa, exit, 0, .built) == null);
}
