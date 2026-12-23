//! The test of a refused allocation at each place of a script (ztcl#2613).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
//!
//!   zig build oom-fuzz -- [--max N] [--once|--after] [--script N] [--at N]
//!                         [--resume N:N:MODE] [--status FILE]
//!                         [--trace] [--list] FILE.tcl ...
//!
//! The scripts are the cases of `tests/unit/*.tcl`: a command `test` keeps
//! each script and its setup in place of a run. The tool runs a script once
//! in a new interpreter and counts its allocations. Then it runs the script
//! again in a new interpreter for each number N of the count, and the
//! allocator refuses allocation N. `--once` refuses one, so the script goes
//! on after the fault, and `--after` refuses each one from N on. With no
//! flag, the tool does both. `--max` gives the most numbers for each
//! script: a longer script gets numbers with an even step.
//!
//! After each run the allocator gives memory again, and the tool checks
//! three things. The counters of the depth, the frame, and the count of the
//! strict hooks must be as before the script. A fixed second script, with
//! procs, traces, a coroutine, and an error, must give the answer that it
//! gives in a new interpreter. After `deinit`, no byte is left. The tool
//! skips a case that changes a command of the second script, and counts it.
//!
//! `--script N --at N --once --trace` runs one case, with the number of the
//! script and of the allocation from a line `FAULT`, and prints the stack of
//! each block that is left.
//!
//! The last line has the count of the scripts that end with an error with no
//! refusal. A large count says that the scripts lack a setup, and then no
//! fault shows little.
//!
//! A panic ends the program. `--status FILE` holds the script and the
//! number of the current run, so a caller can go on after it.

const std = @import("std");
const tcl = @import("ztcl");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Interp = tcl.Interp;

/// Counts the allocations and the live bytes, and refuses some. The threads
/// of a pool use it at the same time.
const Gate = struct {
    child: Allocator,
    count: usize = 0,
    /// The number of the first allocation that gets no memory.
    at: usize = std.math.maxInt(usize),
    once: bool = true,
    live: usize = 0,

    fn allocator(g: *Gate) Allocator {
        return .{ .ptr = g, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn refuse(g: *Gate) bool {
        const n = @atomicRmw(usize, &g.count, .Add, 1, .monotonic);
        return if (g.once) n == g.at else n >= g.at;
    }

    fn alloc(ctx: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        if (g.refuse()) return null;
        const p = g.child.rawAlloc(len, al, ra) orelse return null;
        _ = @atomicRmw(usize, &g.live, .Add, len, .monotonic);
        return p;
    }

    // A growth in place can fail at any time, and the caller then asks for
    // a new block. That request is the one that counts.
    fn resize(ctx: *anyopaque, mem: []u8, al: std.mem.Alignment, len: usize, ra: usize) bool {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        if (len > mem.len or !g.child.rawResize(mem, al, len, ra)) return false;
        _ = @atomicRmw(usize, &g.live, .Sub, mem.len - len, .monotonic);
        return true;
    }

    fn remap(ctx: *anyopaque, mem: []u8, al: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        return if (resize(ctx, mem, al, len, ra)) mem.ptr else null;
    }

    fn free(ctx: *anyopaque, mem: []u8, al: std.mem.Alignment, ra: usize) void {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        _ = @atomicRmw(usize, &g.live, .Sub, mem.len, .monotonic);
        g.child.rawFree(mem, al, ra);
    }
};

const Case = struct {
    name: []const u8,
    setup: []const u8 = "",
    script: []const u8,
    allow: u64,
    tcl: ?tcl.interp.TclVersion = null,
};

const Collect = struct {
    var a: Allocator = undefined;
    var list: std.ArrayList(Case) = .empty;

    fn testCmd(it: *Interp, argv: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.interp.Error!tcl.Value {
        if (argv.len < 4) return .empty;
        var c: Case = .{
            .name = try a.dupe(u8, try it.str(argv[1])),
            .script = try a.dupe(u8, try it.str(argv[2])),
            .allow = 0,
        };
        var i: usize = if (std.mem.eql(u8, try it.str(argv[3]), "-error")) 5 else 4;
        while (i + 1 < argv.len) : (i += 2) {
            const k = try it.str(argv[i]);
            const v = try it.str(argv[i + 1]);
            if (std.mem.eql(u8, k, "-setup")) c.setup = try a.dupe(u8, v);
            if (std.mem.eql(u8, k, "-tcl")) c.tcl = tcl.interp.TclVersion.parse(v);
            if (std.mem.eql(u8, k, "-allow")) c.allow = tcl.interp.Capability.parse(v) orelse 0;
            // The case needs the interpreter of the case before, or a
            // feature that some builds do not have.
            if (std.mem.eql(u8, k, "-interp") or std.mem.eql(u8, k, "-needs")) return .empty;
        }
        try list.append(a, c);
        return .empty;
    }
};

const probe =
    \\namespace eval ::oomprobe {
    \\    variable w 0
    \\    proc r n {if {$n > 0} {return [r [expr {$n - 1}]]}; return [info level]}
    \\    proc run {} {
    \\        variable w
    \\        set out [list [r 20] [info level]]
    \\        set v 1
    \\        trace add variable v write {apply {args {incr ::oomprobe::w}}}
    \\        set v 2
    \\        trace remove variable v write {apply {args {incr ::oomprobe::w}}}
    \\        set v 3
    \\        lappend out $w [catch {error x y z} m o] $m [dict get $o -errorcode]
    \\        lappend out [catch {r a b} m] $m [info coroutine]
    \\        coroutine ::oomprobe::c apply {{} {set x [yield 1]; return $x}}
    \\        lappend out [::oomprobe::c 7] [llength [info commands ::oomprobe::*]]
    \\        lappend out [lsort -integer {3 1 2}] [string toupper abc] [namespace current]
    \\        return $out
    \\    }
    \\}
    \\set ::oomprobe::out [::oomprobe::run]
    \\namespace delete ::oomprobe
;
const probe_script = "::apply {{} {" ++ probe[0..std.mem.indexOf(u8, probe, "set ::oomprobe::out").?] ++
    "\nset r [::oomprobe::run]\n::namespace delete ::oomprobe\n::return $r}}";

const Shape = struct {
    depth: u32,
    lev: u32,
    nest: u32,
    cnest: u32,
    active: u32,
    coro: bool,
    root: bool,
    strict: i64,

    fn of(it: *Interp) Shape {
        var n: i64 = 0;
        for (it.traces.hooks.items) |h| n += @intFromBool(h.strict);
        return .{
            .depth = it.depth,
            .lev = it.lev,
            .nest = it.nest,
            .cnest = it.cnest,
            .active = it.active,
            .coro = it.coro != null,
            .root = it.frame == &it.global,
            .strict = n - @as(i64, it.traces.strict),
        };
    }
};

const Outcome = struct {
    count: usize = 0,
    shape: Shape = undefined,
    text: []const u8 = "",
    left: usize = 0,
    ready: bool = false,
    /// The script ended with an error.
    err: bool = false,
};

/// Runs the case with allocation `at` refused, counted from the start of
/// the script.
fn runCase(a: Allocator, child: Allocator, c: Case, at: usize, once: bool) !Outcome {
    var gate: Gate = .{ .child = child, .once = once };
    var out: Outcome = .{};
    {
        var it: Interp = undefined;
        try it.init(gate.allocator());
        defer it.deinit();
        // A case with the capability `file` reads the files of the host.
        if (c.allow & @backingInt(tcl.interp.Capability.file) != 0) try tcl.fsroot.setHost(&it);
        if (c.allow != 0) try it.allow(c.allow);
        if (c.tcl) |v| try it.setTclVersion(v);
        it.compute_limit = 2_000_000;
        _ = it.eval(c.setup) catch return out;
        const start = gate.count;
        gate.at = if (at == std.math.maxInt(usize)) at else start + at;
        _ = it.eval(c.script) catch {
            out.err = true;
        };
        out.count = gate.count - start;
        gate.at = std.math.maxInt(usize);
        out.shape = .of(&it);
        it.compute_limit = 4_000_000;
        out.text = if (it.eval(probe_script)) |v|
            try a.dupe(u8, try it.str(v))
        else |e|
            try std.fmt.allocPrint(a, "{s}: {s}", .{ @errorName(e), if (e == error.TclError) it.str(it.result) catch "?" else "" });
        out.ready = true;
    }
    out.left = gate.live;
    return out;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var max: usize = 200;
    var modes: []const bool = &.{ true, false };
    var first: usize = 0;
    var only = false;
    var first_at: usize = 0;
    var one_at = false;
    var resume_n: usize = std.math.maxInt(usize);
    var resume_once = true;
    var status: ?Io.File = null;
    var list = false;
    var stacks = false;
    var files: std.ArrayList([]const u8) = .empty;
    var k: usize = 1;
    while (k < args.len) : (k += 1) {
        const arg: []const u8 = args[k];
        const next: []const u8 = if (k + 1 < args.len) args[k + 1] else "";
        if (std.mem.eql(u8, arg, "--once")) {
            modes = &.{true};
        } else if (std.mem.eql(u8, arg, "--after")) {
            modes = &.{false};
        } else if (std.mem.eql(u8, arg, "--list")) {
            list = true;
        } else if (std.mem.eql(u8, arg, "--trace")) {
            stacks = true;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            k += 1;
            if (std.mem.eql(u8, arg, "--max")) {
                max = try std.fmt.parseInt(usize, next, 10);
            } else if (std.mem.eql(u8, arg, "--script")) {
                first = try std.fmt.parseInt(usize, next, 10);
                only = true;
            } else if (std.mem.eql(u8, arg, "--from")) {
                first = try std.fmt.parseInt(usize, next, 10);
            } else if (std.mem.eql(u8, arg, "--resume")) {
                // SCRIPT:NUMBER:once or SCRIPT:NUMBER:after, the run after a panic.
                var it = std.mem.splitScalar(u8, next, ':');
                resume_n = try std.fmt.parseInt(usize, it.first(), 10);
                first = resume_n;
                first_at = try std.fmt.parseInt(usize, it.next() orelse "0", 10);
                resume_once = std.mem.eql(u8, it.next() orelse "once", "once");
            } else if (std.mem.eql(u8, arg, "--at")) {
                first_at = try std.fmt.parseInt(usize, next, 10);
                one_at = true;
            } else if (std.mem.eql(u8, arg, "--status")) {
                status = try Io.Dir.cwd().createFile(io, next, .{});
            } else {
                std.debug.print("oom-fuzz: unknown option {s}\n", .{arg});
                std.process.exit(2);
            }
        } else try files.append(arena, arg);
    }

    Collect.a = arena;
    for (files.items) |path| {
        const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 24));
        var it: Interp = undefined;
        try it.init(init.gpa);
        defer it.deinit();
        try it.register("test", Collect.testCmd);
        _ = it.eval(text) catch |e| std.debug.print("{s}: {s}\n", .{ path, @errorName(e) });
    }

    var scripts: usize = 0;
    var runs: usize = 0;
    var faults: usize = 0;
    var skipped: usize = 0;
    var failed: usize = 0;
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    const clean = (try runCase(arena, std.heap.smp_allocator, .{ .name = "", .script = "", .allow = 0 }, std.math.maxInt(usize), true)).text;
    for (Collect.list.items, 0..) |c, n| {
        if (n < first or (only and n > first)) continue;
        if (list) {
            std.debug.print("{d} {s}\n", .{ n, c.name });
            continue;
        }
        _ = scratch.reset(.retain_capacity);
        const a = scratch.allocator();
        // `deinit` prints the stack of each block that is left.
        var debug: std.heap.DebugAllocator(.{ .stack_trace_frames = 14 }) = .init;
        defer _ = debug.deinit();
        const child = if (stacks) debug.allocator() else std.heap.smp_allocator;
        const good = try runCase(a, child, c, std.math.maxInt(usize), true);
        // A script that changes a command of the probe gives another answer
        // when it ends early, so its runs show nothing.
        if (!good.ready or !std.mem.eql(u8, good.text, clean)) {
            skipped += 1;
            continue;
        }
        scripts += 1;
        failed += @intFromBool(good.err);
        const step = @max(1, good.count / max);
        for (modes) |once| {
            var at: usize = if (one_at or n == resume_n and once == resume_once) first_at else 0;
            if (n == resume_n and once and !resume_once) continue;
            while (at < good.count) : (at += step) {
                if (status) |f| {
                    var buf: [64]u8 = undefined;
                    try f.writePositionalAll(io, try std.fmt.bufPrint(&buf, "{d} {d} {s}          \n", .{ n, at, if (once) "once" else "after" }), 0);
                }
                const got = try runCase(a, child, c, at, once);
                runs += 1;
                const what: ?[]const u8 = if (!std.meta.eql(got.shape, good.shape))
                    try std.fmt.allocPrint(a, "state {any}", .{got.shape})
                else if (!std.mem.eql(u8, got.text, good.text))
                    try std.fmt.allocPrint(a, "probe {s}\n    want {s}", .{ got.text, good.text })
                else if (got.left > good.left)
                    try std.fmt.allocPrint(a, "leak {d} bytes, {d} with no refusal", .{ got.left, good.left })
                else
                    null;
                if (what) |w| {
                    faults += 1;
                    std.debug.print("FAULT {d} {d} {s} {s}\n    {s}\n", .{ n, at, if (once) "once" else "after", c.name, w });
                }
                if (one_at) break;
            }
        }
    }
    if (!list) std.debug.print("scripts: {d}, ended with an error: {d}, skipped: {d}, runs: {d}, faults: {d}\n", .{ scripts, failed, skipped, runs, faults });
    if (faults != 0) std.process.exit(1);
}
