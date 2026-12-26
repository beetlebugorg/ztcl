//! `ztcl test [--allow LIST] [FILE...]`: runs the tests of the project of
//! the current folder.
//!
//! The command reads `ztcl.project` with the reader of `project.zig`,
//! which runs no Tcl. It puts `main` and each file below the paths of
//! `files`, `data`, and `tests` into a zip payload, as `ztcl run` does
//! (`runcmd.zig`). Each test file runs in a new interpreter that has the
//! payload at `//zipfs:/app` and, by default, the capability `embedded`
//! only: it reads the files of the project, and it has no file of the
//! host, no channel, no process, and no socket. So `[info script]` is
//! `//zipfs:/app/tests/NAME.test`, and `source` of a file of the project
//! works as in `ztcl run`.
//!
//! The key `test_allow` of the project and `--allow LIST` give the tests
//! capabilities (ztcl#1371). The key `allow` of the program gives them
//! none. A project file can come from another person, so the capabilities
//! of `test_allow` that `--allow` does not give get the question of
//! `consent.zig`, as in `ztcl run`, before any code of the project runs.
//! The stored answer is for the tests only, and for the files of the
//! payload, the text of `exec_env`, and the folder of the tests
//! (`testsHash`). Before the first file, the command prints each grant
//! and its source. The keys `exec_timeout` and `exec_env` hold for the
//! tests too. The network policy stays `loopback`.
//!
//! The interpreter first runs `test/tcltest.tcl`: the commands of
//! tcltest that a test file uses (`test`, `testConstraint`,
//! `customMatch`, `cleanupTests`). After the file, the command reads the
//! counts of `::tcltest::numTests` and prints a line in the form of
//! tcltest. An error of the file counts as a failure of the file. The
//! status is 0 when each file passes, and 1 otherwise.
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
const consent = @import("consent.zig");
const sa = @import("scriptallow.zig");
const Capability = interp.Capability;

pub const usage = "usage: ztcl test ?--allow LIST? ?FILE ...?\n";

/// The tcltest of a test file.
pub const tcltest = @embedFile("test/tcltest.tcl");

/// The counts of one file.
pub const Counts = struct { total: u32 = 0, passed: u32 = 0, skipped: u32 = 0, failed: u32 = 0 };

/// How the program turns on capabilities in an interpreter: with its
/// hosts of the files, the channels, the clock, and the event loop.
pub const Setup = struct {
    ctx: *const anyopaque,
    allow: *const fn (ctx: *const anyopaque, it: *interp.Interp, bits: u64) anyerror!void,
    /// The environment of the user, for the words `NAME` of `exec_env`.
    env: []const [:0]const u8 = &.{},
};

/// What each test file gets: its capabilities, and the settings of
/// `exec`. The default is no capability.
pub const Grants = struct {
    bits: u64 = 0,
    setup: ?Setup = null,
    exec_timeout: u32 = 0,
    exec_env: ?[]const []const u8 = null,
};

fn writeTo(ctx: ?*anyopaque, bytes: []const u8) void {
    const w: *Io.Writer = @ptrCast(@alignCast(ctx.?));
    w.writeAll(bytes) catch {};
}

/// Runs the test file `name` of the payload in a new interpreter, with the
/// capabilities of `grants` and the output to `out`. Gives the counts, or
/// null after an error of the file, which goes to `out`.
pub fn runFile(gpa: Allocator, payload: []const u8, tcl: interp.TclVersion, name: []const u8, grants: Grants, out: *Io.Writer) !?Counts {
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
    if (grants.bits != 0) {
        try runcmd.applyExec(&it, it.alloc(), grants.exec_timeout, grants.exec_env, if (grants.setup) |s| s.env else &.{});
        if (grants.setup) |s| try s.allow(s.ctx, &it, grants.bits) else try it.allow(grants.bits);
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

/// Runs the command. `args` are the words after `test`, `q` asks for the
/// capabilities of the project in this folder, and `setup` turns them
/// on. Gives the exit code.
pub fn run(io: Io, gpa: Allocator, a: Allocator, dir: Io.Dir, words: []const []const u8, out: *Io.Writer, err: *Io.Writer, q: consent.Asker, setup: Setup) !u8 {
    var args = words;
    if (args.len > 0 and (std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h"))) {
        try out.writeAll(usage);
        return 0;
    }
    var given: u64 = 0;
    while (args.len > 0 and std.mem.eql(u8, args[0], "--allow")) : (args = args[2..]) {
        if (args.len < 2) {
            try err.writeAll("ztcl test: --allow needs a value\n");
            return 64;
        }
        given |= Capability.parse(args[1]) orelse {
            // The lines of `ztcl run --allow`: the word with no control
            // character, a hint, and the names.
            try sa.unknown(err, "ztcl test: --allow: ", args[1]);
            return 64;
        };
    }
    const proj = try runcmd.readProject(io, a, dir, "ztcl test", err) orelse return 1;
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
                try err.print("ztcl test: {s}: not a file of the project (main, files, data, or {s})\n", .{ try sa.cleaned(a, w), try sa.cleaned(a, proj.tests) });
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
            try err.print("ztcl test: no file *.test in {s}\n", .{try sa.cleaned(a, proj.tests)});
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
    // The capabilities of the project need the consent of the user, with
    // the hash of each file that a test can run.
    const wanted = try std.mem.join(a, ",", proj.test_allow);
    const code = try testsHash(a, proj.tests, entries.items, proj.exec_env);
    const answer = try consent.askProject(q, .{ .allow = wanted, .net = null, .code = code, .tests = true }, .{ .allow = given });
    if (answer != .run) return answer.status();
    const own = sa.withIncluded(Capability.parse(wanted) orelse 0);
    const grants: Grants = .{ .bits = own | sa.withIncluded(given), .setup = setup, .exec_timeout = proj.exec_timeout, .exec_env = proj.exec_env };
    try printGrants(a, own, sa.withIncluded(given), out);
    // A test with the capability channels writes to the descriptor.
    try out.flush();
    var sum: Counts = .{};
    var bad: u32 = 0;
    for (names.items) |name| {
        const c = try runFile(gpa, payload, tcl, name, grants, out) orelse {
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

/// The hash of the code of the tests, for the stored answer of the user:
/// the folder of the tests, each file of the payload with its name, and
/// the text of `exec_env`. The files of the folder `tests` run as tests.
/// So a project file that names another folder of the payload as `tests`
/// runs other files with the stored capabilities, and it gets the
/// question again.
fn testsHash(a: Allocator, tests: []const u8, files: []const runcmd.File, exec_env: ?[]const []const u8) Allocator.Error![64]u8 {
    return runcmd.codeHash(std.mem.trimEnd(u8, tests, "/"), "", try runcmd.hashFiles(a, files, exec_env));
}

/// Prints a line for the capabilities of the key `test_allow` and a line
/// for the other ones of `--allow`. With no capability it prints no line.
fn printGrants(a: Allocator, project: u64, flag: u64, out: *Io.Writer) !void {
    if (project != 0) try out.print("capabilities of the tests: {s} (test_allow of {s})\n", .{ try sa.names(a, project, ","), runcmd.file_name });
    if (flag & ~project != 0) try out.print("capabilities of the tests: {s} (--allow)\n", .{try sa.names(a, flag & ~project, ",")});
}

fn payloadOf(a: Allocator, files: []const runcmd.File) ![]u8 {
    return zipwrite.write(a, files, false);
}

fn counts(text: []const u8) !Counts {
    return countsWith(text, .{});
}

fn countsWith(text: []const u8, grants: Grants) !Counts {
    var out_buf: [8192]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buf);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const payload = try payloadOf(arena.allocator(), &.{
        .{ .name = "lib/x.tcl", .data = "proc twice {n} { expr {2 * $n} }" },
        .{ .name = "tests/x.test", .data = text },
    });
    return (try runFile(std.testing.allocator, payload, interp.TclVersion.host_default, "tests/x.test", grants, &out)) orelse error.TestUnexpectedResult;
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

test "test: a file of Tcl requires the package tcltest (#2388)" {
    const c = try counts(
        \\package require tcltest
        \\namespace import ::tcltest::*
        \\test pkg-1 {} -body { package present tcltest } -match glob -result 2.*
    );
    try std.testing.expectEqual(Counts{ .total = 1, .passed = 1 }, c);
}

test "test: a capability of the grants is on, and each other one stays off (#1371)" {
    const closed =
        \\test exec-1 {} -body { llength [info commands exec] } -result 0
        \\test socket-1 {} -body { llength [info commands socket] } -result 0
        \\test file-1 {} -body { catch {file exists /} } -result 1
        \\
    ;
    // With no grant and with a grant of another capability, exec, socket,
    // and file are absent.
    try std.testing.expectEqual(Counts{ .total = 3, .passed = 3 }, try counts(closed));
    try std.testing.expectEqual(Counts{ .total = 4, .passed = 4 }, try countsWith(closed ++
        \\test interp-1 {} -body { interp eval [interp create] {expr 1+1} } -result 2
    , .{ .bits = @backingInt(Capability.interp) }));
    // The command interp needs its grant.
    const c = try counts("test interp-1 {} -body { interp eval [interp create] {expr 1+1} } -result 2");
    try std.testing.expectEqual(@as(u32, 1), c.failed);
}

test "test: the line of each grant and its source (#1371)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const file = @backingInt(Capability.file);
    const exec = sa.withIncluded(@backingInt(Capability.exec));
    const cases = [_]struct { project: u64, flag: u64, want: []const u8 }{
        .{ .project = 0, .flag = 0, .want = "" },
        .{ .project = file, .flag = 0, .want = "capabilities of the tests: file (test_allow of ztcl.project)\n" },
        .{ .project = file, .flag = file, .want = "capabilities of the tests: file (test_allow of ztcl.project)\n" },
    };
    for (cases) |c| {
        var out: Io.Writer.Allocating = .init(arena.allocator());
        try printGrants(arena.allocator(), c.project, c.flag, &out.writer);
        try std.testing.expectEqualStrings(c.want, out.written());
    }
    // exec includes env, and the line shows both.
    var out: Io.Writer.Allocating = .init(arena.allocator());
    try printGrants(arena.allocator(), file, exec, &out.writer);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "exec") != null and std.mem.indexOf(u8, out.written(), "env") != null);
    try std.testing.expect(std.mem.endsWith(u8, out.written(), " (--allow)\n"));
}

test "test: another folder of the tests changes the hash of the code (#1371)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The two folders are in the payload: `data` as files of the program.
    const files = [_]runcmd.File{ .{ .name = "data/x.test", .data = "exec id" }, .{ .name = "tests/x.test", .data = "expr 1" } };
    const one = try testsHash(a, "tests", &files, null);
    try std.testing.expectEqualStrings(&one, &(try testsHash(a, "tests/", &files, null)));
    try std.testing.expect(!std.mem.eql(u8, &one, &(try testsHash(a, "data", &files, null))));
    // A file and the text of exec_env count, as in `ztcl run`.
    try std.testing.expect(!std.mem.eql(u8, &one, &(try testsHash(a, "tests", files[0..1], null))));
    try std.testing.expect(!std.mem.eql(u8, &one, &(try testsHash(a, "tests", &files, &.{"PATH=/tmp"}))));
}
