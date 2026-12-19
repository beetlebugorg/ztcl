//! The test host: it runs the Tcl test files of `tests/unit/`.
//!
//! The host reads each file at run time, so a change of a test needs no
//! compile. Each file runs in an interpreter of its own, with the command
//! `test`. Each case of `test` runs its script in a new interpreter, or
//! in the interpreter of the case before it with `-interp same`. The host
//! compares the result, or the error message and the error code, with
//! the expected text. Files run on threads, one file at a time on each
//! thread. The report has a line for each failure, with the file, the
//! line of the case, and its name.
//!
//! A case has this form, with the options after the expected text:
//!
//!     test NAME SCRIPT RESULT ?-key value ...?
//!     test NAME SCRIPT -error MESSAGE ?-key value ...?
//!
//! The options:
//!
//! - `-setup SCRIPT`: runs before SCRIPT in the same interpreter. An
//!   error in it fails the case.
//! - `-interp same`: runs in the interpreter of the case before.
//! - `-limit N`: the compute limit of SCRIPT, in compute units (default
//!   10,000,000), or `none`. The setup has the default limit.
//! - `-tcl 8.6`, `-tcl 9.0`, `-tcl 9.1`: the Tcl release of the interpreter.
//! - `-allow NAMES`: the capabilities of the interpreter, such as
//!   `package,interp`.
//! - `-errorcode CODE`: the expected error code of an error case.
//! - `-needs coro`, `-needs module:NAME`, `-needs posix`: skips the case
//!   in a build with no coroutines, with no built-in module NAME, or on
//!   Windows.
//! - `-ztcl REASON`: the case shows a behavior of ztcl only. The host runs
//!   it as each other case. `tools/suite/unit-tclsh.tcl` expects tclsh to give
//!   another result.
//! - `-notclsh REASON`: tclsh cannot run the case, for example because
//!   it crashes. `tools/suite/unit-tclsh.tcl` skips it.
//! - `-tclsh PATCHLEVEL`: the case needs a tclsh of that patch level or
//!   later, as for a fix of Tcl 8.6.16. `tools/suite/unit-tclsh.tcl`
//!   skips it in an older tclsh.
//!
//! Only the host program (`zig build test`, `zig build tcl-tests`) and the
//! unit tests use this file. The `ztcl` program, the library, and the wasm build
//! do not have the command `test`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp_mod = @import("interp/interp.zig");
const Interp = interp_mod.Interp;
const Value = interp_mod.Value;
const Error = interp_mod.Error;
const Cmd = interp_mod.Cmd;
const modules = @import("modules.zig");

/// The counts of a run and the text of its failures.
pub const Report = struct {
    pass: usize = 0,
    fail: usize = 0,
    skip: usize = 0,
    /// One line for each failure, then its details.
    text: std.ArrayList(u8) = .empty,

    pub fn deinit(r: *Report, gpa: std.mem.Allocator) void {
        r.text.deinit(gpa);
    }
};

/// The state of one file. The command `test` finds it in `current`.
const FileRun = struct {
    gpa: std.mem.Allocator,
    name: []const u8,
    source: []const u8,
    report: *Report,
    /// The interpreter of the case before, for `-interp same`.
    last: ?*Interp = null,

    fn dropLast(f: *FileRun) void {
        if (f.last) |c| {
            c.deinit();
            f.gpa.destroy(c);
            f.last = null;
        }
    }

    /// The line of the first `test` with the name, from 1.
    fn lineOf(f: *FileRun, name: []const u8) usize {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, f.source, at, name)) |i| : (at = i + 1) {
            const before = std.mem.trimEnd(u8, f.source[0..i], "{\" ");
            if (std.mem.endsWith(u8, before, "test")) return 1 + std.mem.count(u8, f.source[0..i], "\n");
        }
        return 0;
    }

    fn failCase(f: *FileRun, name: []const u8, comptime fmt: []const u8, args: anytype) void {
        f.report.fail += 1;
        const w = &f.report.text;
        w.print(f.gpa, "{s}:{d}: {s}\n", .{ f.name, f.lineOf(name), name }) catch {};
        w.print(f.gpa, fmt ++ "\n", args) catch {};
    }
};

threadlocal var current: ?*FileRun = null;

/// The compute limit of a case and of its setup.
const default_limit: u64 = 10_000_000;

const Options = struct {
    setup: ?[]const u8 = null,
    same: bool = false,
    limit: u64 = default_limit,
    tcl: ?interp_mod.TclVersion = null,
    allow: u64 = 0,
    errorcode: ?[]const u8 = null,
    needs: ?[]const u8 = null,
};

fn usage(it: *Interp) Error!Value {
    return it.fail("wrong # args: should be \"test name script result ?-key value ...?\" or \"test name script -error message ?-key value ...?\"", .{});
}

/// The command `test` of a file. See the top of the file.
fn testCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const f = current orelse return it.fail("test: no file runs", .{});
    if (argv.len < 4) return usage(it);
    const name = try it.str(argv[1]);
    const script = try it.str(argv[2]);
    var is_error = false;
    var want = try it.str(argv[3]);
    var rest = argv[4..];
    if (std.mem.eql(u8, want, "-error")) {
        if (argv.len < 5) return usage(it);
        is_error = true;
        want = try it.str(argv[4]);
        rest = argv[5..];
    }
    if (rest.len % 2 != 0) return usage(it);
    var o: Options = .{};
    var i: usize = 0;
    while (i < rest.len) : (i += 2) {
        const k = try it.str(rest[i]);
        const v = try it.str(rest[i + 1]);
        if (std.mem.eql(u8, k, "-setup")) {
            o.setup = v;
        } else if (std.mem.eql(u8, k, "-interp")) {
            if (!std.mem.eql(u8, v, "same")) return it.fail("test: bad -interp \"{s}\": must be same", .{v});
            o.same = true;
        } else if (std.mem.eql(u8, k, "-limit")) {
            o.limit = if (std.mem.eql(u8, v, "none")) std.math.maxInt(u64) else std.fmt.parseInt(u64, v, 10) catch return it.fail("test: bad -limit \"{s}\"", .{v});
        } else if (std.mem.eql(u8, k, "-tcl")) {
            o.tcl = interp_mod.TclVersion.parse(v) orelse return it.fail("test: bad -tcl \"{s}\": must be 8.6, 9.0, or 9.1", .{v});
        } else if (std.mem.eql(u8, k, "-allow")) {
            o.allow = @import("caps.zig").Capability.parse(v) orelse return it.fail("test: bad -allow \"{s}\"", .{v});
        } else if (std.mem.eql(u8, k, "-errorcode")) {
            o.errorcode = v;
        } else if (std.mem.eql(u8, k, "-needs")) {
            o.needs = v;
        } else if (std.mem.eql(u8, k, "-ztcl") or std.mem.eql(u8, k, "-notclsh") or std.mem.eql(u8, k, "-tclsh")) {
            // Notes for tools/suite/unit-tclsh.tcl only.
        } else return it.fail("test: unknown option \"{s}\"", .{k});
    }
    if (o.needs) |n| {
        const have = if (std.mem.eql(u8, n, "coro"))
            @import("coro.zig").supported
        else if (std.mem.eql(u8, n, "posix"))
            @import("builtin").os.tag != .windows
        else if (std.mem.startsWith(u8, n, "module:"))
            modules.find(n["module:".len..]) != null
        else
            return it.fail("test: bad -needs \"{s}\"", .{n});
        if (!have) {
            f.report.skip += 1;
            return .{ .str = "" };
        }
    }
    runCase(f, name, script, want, is_error, o) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .str = "" };
}

fn runCase(f: *FileRun, name: []const u8, script: []const u8, want: []const u8, is_error: bool, o: Options) error{OutOfMemory}!void {
    if (!o.same or f.last == null) {
        f.dropLast();
        const c = try f.gpa.create(Interp);
        c.init(f.gpa) catch |e| {
            f.gpa.destroy(c);
            return e;
        };
        f.last = c;
        if (o.allow != 0) try c.allow(o.allow);
        if (o.tcl) |v| try c.setTclVersion(v);
    }
    const c = f.last.?;
    c.compute_limit = default_limit;
    if (o.setup) |s| {
        if (c.eval(s)) |_| {} else |e| {
            const msg = if (e == error.TclError) c.str(c.result) catch "?" else @errorName(e);
            return f.failCase(name, "  setup failed: {s}", .{msg});
        }
    }
    c.compute_limit = o.limit;
    var got_error = false;
    var got: []const u8 = undefined;
    if (c.eval(script)) |v| {
        got = try c.str(v);
    } else |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        if (e != error.TclError) return f.failCase(name, "  zig error: {s}", .{@errorName(e)});
        got_error = true;
        got = try c.str(c.result);
    }
    if (got_error != is_error or !std.mem.eql(u8, got, want)) {
        return f.failCase(name, "  got {s}: {s}\n  want {s}: {s}", .{
            if (got_error) "error" else "result", got,
            if (is_error) "error" else "result",  want,
        });
    }
    if (o.errorcode) |code| {
        const have = try c.str(c.err.code);
        if (!std.mem.eql(u8, have, code)) return f.failCase(name, "  got errorcode: {s}\n  want errorcode: {s}", .{ have, code });
    }
    f.report.pass += 1;
}

/// Runs the Tcl test text `source` of the file `name`, and adds its counts
/// and failures to `report`. A Zig test can call it with the text of a
/// case. An error of the file itself, outside a case, is a failure.
pub fn runSource(gpa: std.mem.Allocator, name: []const u8, source: []const u8, report: *Report) error{OutOfMemory}!void {
    var f: FileRun = .{ .gpa = gpa, .name = name, .source = source, .report = report };
    defer f.dropLast();
    var it: Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try it.register("test", testCmd);
    const before = current;
    current = &f;
    defer current = before;
    if (it.eval(source)) |_| {} else |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        const msg = if (e == error.TclError) it.str(it.last_info) catch "?" else @errorName(e);
        report.fail += 1;
        try report.text.print(gpa, "{s}: the file failed outside a case\n  {s}\n", .{ name, msg });
    }
}

const Job = struct {
    names: []const []const u8,
    texts: []const []const u8,
    reports: []Report,
    /// The files in the order of the runs: the longest text first.
    order: []const usize,
    next: std.atomic.Value(usize) = .init(0),
    leaks: std.atomic.Value(usize) = .init(0),

    /// Runs files until none is left. Each thread has an allocator of
    /// its own with no lock, and checks it for leaks at the end. The
    /// text of a report uses the page allocator, so that it outlives
    /// the allocator of the thread.
    fn work(j: *Job) void {
        var debug_alloc: std.heap.DebugAllocator(.{ .thread_safe = false }) = .init;
        while (true) {
            const at = j.next.fetchAdd(1, .monotonic);
            if (at >= j.names.len) break;
            const k = j.order[at];
            var r: Report = .{};
            runSource(debug_alloc.allocator(), j.names[k], j.texts[k], &r) catch {
                r.fail += 1;
            };
            j.reports[k].pass = r.pass;
            j.reports[k].fail = r.fail;
            j.reports[k].skip = r.skip;
            j.reports[k].text.appendSlice(std.heap.page_allocator, r.text.items) catch {};
            r.deinit(debug_alloc.allocator());
        }
        if (debug_alloc.deinit() == .leak) _ = j.leaks.fetchAdd(1, .monotonic);
    }
};

/// The main function of the host program: `ztcl-tcl-tests ?-j N? PATH...`.
/// A path is a `.tcl` file or a folder of them. It prints the failures
/// and the counts, and exits with 1 on a failure.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var threads: usize = std.Thread.getCpuCount() catch 1;
    var names: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "-j") and i + 1 < args.len) {
            i += 1;
            threads = @max(1, std.fmt.parseInt(usize, args[i], 10) catch 1);
        } else if (std.mem.endsWith(u8, a, ".tcl")) {
            try names.append(arena, a);
        } else {
            var dir = std.Io.Dir.cwd().openDir(io, a, .{ .iterate = true }) catch |e| {
                std.debug.print("tcl-tests: cannot open {s}: {s}\n", .{ a, @errorName(e) });
                std.process.exit(2);
            };
            defer dir.close(io);
            var iter = dir.iterate();
            while (try iter.next(io)) |e| {
                if (e.kind == .file and std.mem.endsWith(u8, e.name, ".tcl"))
                    try names.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{ a, e.name }));
            }
        }
    }
    if (names.items.len == 0) {
        std.debug.print("usage: ztcl-tcl-tests ?-j N? PATH...\n", .{});
        std.process.exit(2);
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    const texts = try arena.alloc([]const u8, names.items.len);
    for (names.items, texts) |n, *t| t.* = try std.Io.Dir.cwd().readFileAlloc(io, n, arena, .limited(64 << 20));

    const reports = try arena.alloc(Report, names.items.len);
    for (reports) |*r| r.* = .{};
    const order = try arena.alloc(usize, names.items.len);
    for (order, 0..) |*o, k| o.* = k;
    std.mem.sort(usize, order, texts, struct {
        fn longer(t: []const []const u8, x: usize, y: usize) bool {
            return t[x].len > t[y].len;
        }
    }.longer);
    var job: Job = .{ .names = names.items, .texts = texts, .reports = reports, .order = order };
    const n = @min(threads, names.items.len);
    const pool = try arena.alloc(std.Thread, n);
    for (pool) |*t| t.* = try std.Thread.spawn(.{ .stack_size = 32 << 20 }, Job.work, .{&job});
    for (pool) |t| t.join();

    var total: Report = .{};
    for (reports) |*r| {
        total.pass += r.pass;
        total.fail += r.fail;
        total.skip += r.skip;
        if (r.text.items.len > 0) std.debug.print("{s}", .{r.text.items});
        r.deinit(std.heap.page_allocator);
    }
    if (job.leaks.load(.monotonic) > 0) {
        std.debug.print("tcl-tests: memory leaked\n", .{});
        total.fail += 1;
    }
    std.debug.print("tcl-tests: {d} pass, {d} fail, {d} skip, {d} files\n", .{ total.pass, total.fail, total.skip, names.items.len });
    if (total.fail > 0) std.process.exit(1);
}

test "a Zig test runs Tcl cases through the host" {
    const gpa = std.testing.allocator;
    var r: Report = .{};
    defer r.deinit(gpa);
    try runSource(gpa, "inline",
        \\test one {expr {1 + 2}} 3
        \\test two {error boom} -error boom -errorcode NONE
        \\test three {incr x} 2 -setup {set x 1}
        \\test four {set x} 2 -interp same
        \\test five {set y} 1
    , &r);
    try std.testing.expectEqual(@as(usize, 4), r.pass);
    try std.testing.expectEqual(@as(usize, 1), r.fail);
    try std.testing.expect(std.mem.indexOf(u8, r.text.items, "inline:5: five") != null);
}
