//! `ztcl test [FILE...]`: runs the tests of the project of the current
//! folder.
//!
//! The command reads `ztcl.project` with the reader of `project.zig`,
//! which runs no Tcl. It puts `main` and each file below the paths of
//! `files`, `data`, and `tests` into a zip payload, as `ztcl run` does
//! (`runcmd.zig`). Each test file runs in a new interpreter that has the
//! payload at `//zipfs:/app` and the capability `embedded` only: it reads
//! the files of the project, and it has no file of the host, no channel,
//! no process, no socket, and no clock. So `[info script]` is
//! `//zipfs:/app/tests/NAME.test`, and `source` of a file of the project
//! works as in `ztcl run`.
//!
//! The interpreter first runs `test/tcltest.tcl`: the commands of
//! tcltest that a test file uses (`test`, `testConstraint`,
//! `customMatch`, `cleanupTests`). After the file, the command reads the
//! counts of `::tcltest::numTests` and prints a line in the form of
//! tcltest. An error of the file counts as a failure of the file. The
//! status is 0 when each file passes, and 1 otherwise.
//!
//! The key `test_allow` of the project file and the flag `--allow a,b`
//! add capabilities to each test file (ztcl#1371). The caller gives a
//! `Grant`, which turns them on with the hosts of the program, as
//! `--allow` of `ztcl` does. With no grant, the bits go to the
//! interpreter with no host.
//!
//! The files are the words after `test`, or else each file
//! `tests/*.test` below the folder of the key `tests`, in sorted order.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const runcmd = @import("runcmd.zig");
const zipwrite = @import("../zipwrite.zig");
const interp = @import("../interp/interp.zig");
const vfs = @import("../vfs.zig");
const envcmd = @import("envcmd.zig");
const value = @import("../value.zig");

pub const usage = "usage: ztcl test ?--allow CAP,CAP? ?FILE ...?\n";

/// Turns on the capabilities `bits` in a test interpreter, with the hosts
/// of the program.
pub const Grant = struct {
    ctx: ?*anyopaque = null,
    apply: *const fn (ctx: ?*anyopaque, it: *interp.Interp, bits: u64) anyerror!void,
};

/// The tcltest of a test file.
pub const tcltest = @embedFile("test/tcltest.tcl");

/// The counts of one file.
pub const Counts = struct { total: u32 = 0, passed: u32 = 0, skipped: u32 = 0, failed: u32 = 0 };

fn writeTo(ctx: ?*anyopaque, bytes: []const u8) void {
    const w: *Io.Writer = @ptrCast(@alignCast(ctx.?));
    w.writeAll(bytes) catch {};
}

/// Runs the test file `name` of the payload in a new interpreter, with the
/// output to `out`. Gives the counts, or null after an error of the file,
/// which goes to `out`.
pub fn runFile(gpa: Allocator, payload: []const u8, tcl: interp.TclVersion, name: []const u8, out: *Io.Writer, bits: u64, grant: ?Grant) !?Counts {
    var it: interp.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.output = .{ .ctx = out, .write = writeTo };
    it.mem_limit = envcmd.default_mem;
    vfs.mountBytes(&it, "app", "", payload) catch |e| {
        try out.print("{s}: the payload: {s}\n", .{ name, @errorName(e) });
        return null;
    };
    try it.setTclVersion(tcl);
    try it.allow(@backingInt(interp.Capability.embedded));
    if (bits != 0) {
        if (grant) |g| g.apply(g.ctx, &it, bits) catch |e| {
            try out.print("{s}: the capabilities: {s}\n", .{ name, @errorName(e) });
            return null;
        } else try it.allow(bits);
    }
    _ = it.eval(tcltest) catch {
        try out.print("{s}: the tcltest of ztcl test failed: {s}\n", .{ name, it.str(it.result) catch "error" });
        return null;
    };
    const a = it.alloc();
    const path = try std.fmt.allocPrint(a, "//zipfs:/app/{s}", .{name});
    try it.setVar("argv0", .{ .str = path });
    const cmd = try value.newList(a, &.{ .{ .str = "source" }, .{ .str = path } });
    _ = it.eval(try it.str(cmd)) catch {
        try out.print("{s}: error: {s}\n", .{ name, it.str(it.result) catch "error" });
        return null;
    };
    const v = it.eval("dict values $::tcltest::numTests") catch return null;
    var c: Counts = .{};
    var words = std.mem.tokenizeScalar(u8, try it.str(v), ' ');
    inline for (.{ "total", "passed", "skipped", "failed" }) |f| {
        @field(c, f) = std.fmt.parseInt(u32, words.next() orelse "0", 10) catch 0;
    }
    return c;
}

/// Runs the command. `args` are the words after `test`. Gives the exit
/// code.
pub fn run(io: Io, gpa: Allocator, a: Allocator, dir: Io.Dir, args_in: []const []const u8, out: *Io.Writer, err: *Io.Writer, grant: ?Grant) !u8 {
    var args = args_in;
    if (args.len > 0 and (std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h"))) {
        try out.writeAll(usage);
        return 0;
    }
    var bits: u64 = 0;
    while (args.len > 0 and std.mem.eql(u8, args[0], "--allow")) {
        if (args.len < 2) {
            try err.writeAll(usage);
            return 1;
        }
        bits |= interp.Capability.parse(args[1]) orelse {
            try err.print("ztcl test: bad capability list \"{s}\"\n", .{args[1]});
            return 1;
        };
        args = args[2..];
    }
    const proj = try runcmd.readProject(io, a, dir, "ztcl test", err) orelse return 1;
    for (proj.test_allow) |n| bits |= @backingInt(std.meta.stringToEnum(interp.Capability, n).?);
    if (proj.requires.len > 0) {
        try err.writeAll("ztcl test: ztcl test does not yet load the packages of requires\n");
        return 1;
    }
    var files: std.ArrayList(runcmd.File) = .empty;
    if (proj.main) |m| if (!try runcmd.addPathOf(io, a, dir, "ztcl test", m, &files, err)) return 1;
    for ([_][]const []const u8{ proj.files, proj.data }) |list| for (list) |path| {
        if (!try runcmd.addPathOf(io, a, dir, "ztcl test", path, &files, err)) return 1;
    };
    if (!try runcmd.addPathOf(io, a, dir, "ztcl test", proj.tests, &files, err)) return 1;
    // One entry for each name: a test folder can be in `files` too.
    var entries: std.ArrayList(runcmd.File) = .empty;
    for (files.items) |f| {
        const seen = for (entries.items) |e| {
            if (std.mem.eql(u8, e.name, f.name)) break true;
        } else false;
        if (!seen) try entries.append(a, f);
    }
    var names: std.ArrayList([]const u8) = .empty;
    if (args.len > 0) {
        for (args) |w| {
            const name = try a.dupe(u8, w);
            std.mem.replaceScalar(u8, name, '\\', '/');
            const found = for (entries.items) |e| {
                if (std.mem.eql(u8, e.name, name)) break true;
            } else false;
            if (!runcmd.relative(name) or !found) {
                try err.print("ztcl test: {s}: not a file of the project (main, files, data, or {s})\n", .{ w, proj.tests });
                return 1;
            }
            try names.append(a, name);
        }
    } else {
        const prefix = try std.fmt.allocPrint(a, "{s}/", .{std.mem.trimEnd(u8, proj.tests, "/")});
        for (entries.items) |e| {
            if (std.mem.startsWith(u8, e.name, prefix) and std.mem.endsWith(u8, e.name, ".test")) try names.append(a, e.name);
        }
        if (names.items.len == 0) {
            try err.print("ztcl test: no file *.test in {s}\n", .{proj.tests});
            return 1;
        }
    }
    const payload = zipwrite.write(a, entries.items, false) catch |e| switch (e) {
        error.TooLarge => {
            try err.writeAll("ztcl test: the files of the project are too large for a payload\n");
            return 1;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    const tcl = proj.tcl orelse interp.TclVersion.host_default;
    var sum: Counts = .{};
    var bad: u32 = 0;
    for (names.items) |name| {
        const c = try runFile(gpa, payload, tcl, name, out, bits, grant) orelse {
            bad += 1;
            try out.flush();
            continue;
        };
        try out.print("{s}:\tTotal\t{d}\tPassed\t{d}\tSkipped\t{d}\tFailed\t{d}\n", .{ name, c.total, c.passed, c.skipped, c.failed });
        try out.flush();
        inline for (.{ "total", "passed", "skipped", "failed" }) |f| @field(sum, f) += @field(c, f);
    }
    if (names.items.len > 1) {
        try out.print("all:\tTotal\t{d}\tPassed\t{d}\tSkipped\t{d}\tFailed\t{d}", .{ sum.total, sum.passed, sum.skipped, sum.failed });
        if (bad > 0) try out.print("\tfiles with an error\t{d}", .{bad});
        try out.writeAll("\n");
    }
    return if (sum.failed == 0 and bad == 0) 0 else 1;
}

fn payloadOf(a: Allocator, files: []const runcmd.File) ![]u8 {
    return zipwrite.write(a, files, false);
}

fn counts(text: []const u8) !Counts {
    return countsWith(text, 0);
}

fn countsWith(text: []const u8, bits: u64) !Counts {
    var out_buf: [8192]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buf);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const payload = try payloadOf(arena.allocator(), &.{
        .{ .name = "lib/x.tcl", .data = "proc twice {n} { expr {2 * $n} }" },
        .{ .name = "tests/x.test", .data = text },
    });
    return (try runFile(std.testing.allocator, payload, interp.TclVersion.host_default, "tests/x.test", &out, bits, null)) orelse error.TestUnexpectedResult;
}

test "test: a file sources the project, and the counts of each kind" {
    const c = try counts(
        \\source [file join [file dirname [info script]] .. lib x.tcl]
        \\test twice-1 {} -body { twice 2 } -result 4
        \\test twice-2 {} { twice 3 } 6
        \\test twice-3 {} -body { twice 3 } -result 7
        \\test twice-4 {} -constraints off -body { twice 3 } -result 6
        \\test err-1 {} -body { error boom } -returnCodes error -result boom
        \\test glob-1 {} -body { twice 21 } -match glob -result 4*
        \\test out-1 {} -body { puts hi } -output "hi\n"
    );
    try std.testing.expectEqual(Counts{ .total = 7, .passed = 5, .skipped = 1, .failed = 1 }, c);
}

test "test: the file has no capability of the host but clock" {
    const c = try counts(
        \\test file-1 {} -body { catch {open /etc/passwd} } -result 1
        \\test exec-1 {} -body { llength [info commands exec] } -result 0
        \\test socket-1 {} -body { llength [info commands socket] } -result 0
        \\test clock-1 {} -body { llength [info commands clock] } -result 1
    );
    try std.testing.expectEqual(Counts{ .total = 4, .passed = 4 }, c);
}

test "test: the capabilities of test_allow and --allow (#1371)" {
    const text =
        \\test interp-1 {} -body { llength [info commands interp] } -result 1
    ;
    try std.testing.expectEqual(Counts{ .total = 1, .failed = 1 }, try counts(text));
    try std.testing.expectEqual(Counts{ .total = 1, .passed = 1 }, try countsWith(text, @backingInt(interp.Capability.interp)));
}

test "test: a file of Tcl requires the package tcltest (#2388)" {
    const c = try counts(
        \\package require tcltest
        \\namespace import ::tcltest::*
        \\test pkg-1 {} -body { package present tcltest } -match glob -result 2.*
    );
    try std.testing.expectEqual(Counts{ .total = 1, .passed = 1 }, c);
}
