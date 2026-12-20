//! The benchmark of the full compile of an app: `zig build compile-bench`.
//!
//! An app is a set of Tcl files, or one wasm module. The time of an app
//! is the time from its bytes to code that is ready to run, with no run
//! of the app.
//!
//! A Tcl app goes through four phases. `parse` parses each file and the
//! bodies of `namespace eval`, `oo::class create`, `oo::define`, the
//! `snit` types, and `if`. Each `proc`, `method`, `typemethod`,
//! `constructor`, and `destructor` of those bodies is a proc of the app.
//! `body` parses the body of each proc, `bytecode` compiles it
//! (`vm.compileProc`), and `tier1` makes its machine code into an
//! executable region, as the JIT does at the first call
//! (`jit/tier1.zig`). The definitions of the procs run before the clock
//! starts, so each proc has its own `Proc` record.
//!
//! A wasm app goes through two phases: `decode` decodes and validates
//! the module (`wasmrt/module.zig`), and `jit` makes the machine code of
//! all its functions (`wasmrt/jit.zig`).
//!
//! Each app runs `-runs N` times (11 by default) in a new interpreter,
//! and the line gives the median of each phase.
//!
//! On Linux the program also counts the user instructions of the phases
//! (`perf_event_open`), with the threads of the phases.
//!
//! The compile-time regression check: `-base FILE` reads a line
//! `NAME<TAB>MS<TAB>INSTRUCTIONS<TAB>BYTES` for each app, and the
//! program exits with status 1 when the median for each KB of input of
//! an app is more than the base plus `-margin` per cent (10 by default). It compares the instructions when
//! the base and the run have them, else the time. `-write FILE` writes
//! those lines for the apps of the run.
//!
//! Usage: `compile-bench [-runs N] [-base FILE] [-margin PCT] [-write FILE] [-name NAME] FILE... [-- ...]`.
//! `--` starts the next app. A file that ends in `.wasm` is a wasm app.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tcl = @import("ztcl");
const interp = tcl.interp;
const vm = tcl.vm;
const value = tcl.value;
const Interp = interp.Interp;

const Allocator = std.mem.Allocator;

const phases = 4;

/// The column after the phases: tier 1 with no region (`tier1.assembleOnly`), not in the total.
const asm_only = phases;

const Sample = struct {
    t: [phases + 1]u64 = @splat(0),
    procs: usize = 0,
    compiled: usize = 0,
    code_bytes: usize = 0,
    /// The user instructions of the phases, or 0 with no counter.
    ins: u64 = 0,
};

/// The counter of the user instructions of the process and its threads
/// (`perf_event_open`), or -1.
var counter: i32 = -1;

fn openCounter() void {
    if (comptime @import("builtin").os.tag != .linux) return;
    const linux = std.os.linux;
    var attr: linux.perf_event_attr = .{ .type = .HARDWARE, .config = @backingInt(linux.PERF.COUNT.HW.INSTRUCTIONS) };
    attr.flags.inherit = true;
    attr.flags.exclude_kernel = true;
    attr.flags.exclude_hv = true;
    const rc = linux.perf_event_open(&attr, 0, -1, -1, 0);
    if (linux.errno(rc) == .SUCCESS) counter = @intCast(rc);
}

fn instructions() u64 {
    if (comptime @import("builtin").os.tag != .linux) return 0;
    if (counter < 0) return 0;
    var v: u64 = 0;
    _ = std.os.linux.read(counter, std.mem.asBytes(&v), 8);
    return v;
}

/// The start of a timed phase.
const Mark = struct {
    t: u64,
    ins: u64,

    fn start(io: Io) Mark {
        return .{ .t = now(io), .ins = instructions() };
    }

    /// Adds the time of the phase `p` to `s`, and its instructions when
    /// the phase is in the total.
    fn stop(m: Mark, io: Io, s: *Sample, p: usize) void {
        const ins = instructions();
        s.t[p] = now(io) - m.t;
        if (p < phases) s.ins += ins - m.ins;
    }
};

const Body = struct { args: value.Value, body: value.Value };

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var runs: usize = 11;
    var base: ?[]const u8 = null;
    var margin: f64 = 10;
    var write: ?[]const u8 = null;
    var lines: std.ArrayList(u8) = .empty;
    var name: ?[]const u8 = null;
    var files: std.ArrayList([]const u8) = .empty;
    var over = false;
    var out_buf: [4096]u8 = undefined;
    var fw: Io.File.Writer = .init(.stdout(), io, &out_buf);
    const out = &fw.interface;
    try out.print("{s:<14} {s:>9} {s:>6} {s:>6} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8} {s:>9} {s:>9}\n", .{ "app", "bytes", "procs", "jit", "parse", "body", "bytecode", "tier1", "total", "bytes/ms", "asm", "code", "Minstr" });
    openCounter();
    var i: usize = 1;
    while (i <= args.len) : (i += 1) {
        const arg: []const u8 = if (i < args.len) args[i] else "--";
        if (std.mem.eql(u8, arg, "-runs") and i + 1 < args.len) {
            i += 1;
            runs = try std.fmt.parseInt(usize, args[i], 10);
        } else if (std.mem.eql(u8, arg, "-base") and i + 1 < args.len) {
            i += 1;
            base = try Io.Dir.cwd().readFileAlloc(io, args[i], arena, .limited(1 << 20));
        } else if (std.mem.eql(u8, arg, "-margin") and i + 1 < args.len) {
            i += 1;
            margin = try std.fmt.parseFloat(f64, args[i]);
        } else if (std.mem.eql(u8, arg, "-write") and i + 1 < args.len) {
            i += 1;
            write = args[i];
        } else if (std.mem.eql(u8, arg, "-name") and i + 1 < args.len) {
            i += 1;
            name = args[i];
        } else if (std.mem.eql(u8, arg, "--")) {
            if (files.items.len == 0) continue;
            const app = name orelse std.fs.path.basename(files.items[0]);
            const got = try runApp(gpa, io, arena, out, app, files.items, runs);
            try lines.print(arena, "{s}\t{d:.2}\t{d}\t{d}\n", .{ app, got.ms, got.ins, got.bytes });
            if (base) |text| if (baseOf(text, app)) |b| {
                // The instructions when both counts have them: the time
                // changes with the load of the host. Each count is for one
                // KB of input, so a change of the files of an app moves it
                // less.
                const by_ins = got.ins != 0 and b.ins != 0;
                const was: f64 = (if (by_ins) @as(f64, @floatFromInt(b.ins)) else b.ms) * 1024 / @as(f64, @floatFromInt(@max(b.bytes, 1)));
                const now_v: f64 = (if (by_ins) @as(f64, @floatFromInt(got.ins)) else got.ms) * 1024 / @as(f64, @floatFromInt(@max(got.bytes, 1)));
                const top = was * (1 + margin / 100);
                const unit = if (by_ins) "instructions/KB" else "ms/KB";
                if (now_v > top) {
                    try out.print("FAIL {s}: the compile went up: {d:.2} {s}, base {d:.2}, limit {d:.2}\n", .{ app, now_v, unit, was, top });
                    over = true;
                } else try out.print("ok {s}: {d:.2} {s}, base {d:.2}, limit {d:.2}\n", .{ app, now_v, unit, was, top });
            };
            files = .empty;
            name = null;
        } else try files.append(arena, arg);
    }
    try out.flush();
    if (write) |w| try Io.Dir.cwd().writeFile(io, .{ .sub_path = w, .data = lines.items });
    if (over) std.process.exit(1);
}

/// The median time and the median instructions of an app.
const Result = struct { ms: f64, ins: u64, bytes: usize };

/// The line of `app` in a base file (`NAME<TAB>MS<TAB>INSTRUCTIONS<TAB>BYTES`), or null.
fn baseOf(text: []const u8, app: []const u8) ?Result {
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var f = std.mem.tokenizeAny(u8, line, "\t\r");
        if (!std.mem.eql(u8, f.next() orelse continue, app)) continue;
        const t = std.fmt.parseFloat(f64, f.next() orelse return null) catch return null;
        const n = std.fmt.parseInt(u64, f.next() orelse "0", 10) catch 0;
        const len = std.fmt.parseInt(usize, f.next() orelse return null, 10) catch return null;
        return .{ .ms = t, .ins = n, .bytes = len };
    }
    return null;
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

/// Runs one app `runs` times and prints its line. Returns the median of
/// the total and of the instructions.
fn runApp(gpa: Allocator, io: Io, arena: Allocator, out: *Io.Writer, name: []const u8, files: []const []const u8, runs: usize) !Result {
    var texts: std.ArrayList([]const u8) = .empty;
    var bytes: usize = 0;
    for (files) |f| {
        const t = try Io.Dir.cwd().readFileAlloc(io, f, arena, .unlimited);
        bytes += t.len;
        try texts.append(arena, t);
    }
    const wasm = std.mem.endsWith(u8, files[0], ".wasm");
    const samples = try arena.alloc(Sample, runs);
    for (samples) |*s| s.* = if (wasm) try wasmRun(gpa, io, texts.items[0]) else try tclRun(gpa, io, texts.items);
    var med: [phases + 2]f64 = undefined;
    const col = try arena.alloc(u64, runs);
    for (0..phases + 2) |p| {
        for (samples, col) |s, *c| {
            c.* = 0;
            if (p == phases + 1) {
                for (s.t[0..phases]) |x| c.* += x;
            } else c.* = s.t[p];
        }
        std.mem.sortUnstable(u64, col, {}, std.sort.asc(u64));
        med[p] = ms(col[runs / 2]);
    }
    for (samples, col) |x, *c| c.* = x.ins;
    std.mem.sortUnstable(u64, col, {}, std.sort.asc(u64));
    const ins = col[runs / 2];
    const s = samples[0];
    try out.print("{s:<14} {d:>9} {d:>6} {d:>6} {d:>8.2} {d:>8.2} {d:>8.2} {d:>8.2} {d:>8.2} {d:>8.0} {d:>8.2} {d:>9} {d:>9.2}\n", .{ name, bytes, s.procs, s.compiled, med[0], med[1], med[2], med[3], med[5], @as(f64, @floatFromInt(bytes)) / med[5], med[4], s.code_bytes, @as(f64, @floatFromInt(ins)) / 1e6 });
    try out.flush();
    return .{ .ms = med[5], .ins = ins, .bytes = bytes };
}

fn now(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).toNanoseconds());
}

/// The heads of the commands whose last word is a script of definitions.
const scopes = [_][]const u8{ "namespace", "oo::class", "oo::define", "oo::objdefine", "snit::type", "snit::widget", "snit::widgetadaptor", "itcl::class", "class" };

fn isScope(head: []const u8) bool {
    for (scopes) |s| if (std.mem.eql(u8, head, s)) return true;
    return false;
}

/// Finds the procs of `script` and of the scripts of its scopes.
fn walk(it: *Interp, a: Allocator, script: *interp.Script, list: *std.ArrayList(Body), depth: u32) !void {
    if (depth > 16) return;
    for (script.cmds) |*cmd| {
        if (cmd.words.len == 0 or cmd.has_expand) continue;
        var lit = true;
        for (cmd.words) |w| {
            if (w.kind != .lit) lit = false;
        }
        if (!lit) continue;
        const v = cmd.words;
        const head = it.str(v[0].kind.lit) catch continue;
        const n = v.len;
        if (n == 4 and (eq(head, "proc") or eq(head, "method") or eq(head, "typemethod"))) {
            try list.append(a, .{ .args = v[2].kind.lit, .body = v[3].kind.lit });
        } else if (n == 3 and eq(head, "constructor")) {
            try list.append(a, .{ .args = v[1].kind.lit, .body = v[2].kind.lit });
        } else if (n == 2 and eq(head, "destructor")) {
            try list.append(a, .{ .args = .{ .str = "" }, .body = v[1].kind.lit });
        } else if (n >= 3 and (isScope(head) or eq(head, "if"))) {
            // The last word, and for `if` each body after a condition.
            const is_if = eq(head, "if");
            var k: usize = if (is_if) 2 else n - 1;
            while (k < n) : (k += 2) {
                const t = it.str(v[k].kind.lit) catch continue;
                if (eq(t, "elseif")) continue;
                if (eq(t, "else") or eq(t, "then")) {
                    k -= 1;
                    continue;
                }
                const sub = it.compile(t) catch continue;
                try walk(it, a, sub, list, depth + 1);
                if (!is_if) break;
            }
        }
    }
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn tclRun(gpa: Allocator, io: Io, texts: []const []const u8) !Sample {
    var s: Sample = .{};
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var it: Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.disableJit();

    // Parse.
    var list: std.ArrayList(Body) = .empty;
    var t0 = Mark.start(io);
    for (texts) |text| {
        const parsed = it.compile(try it.alloc().dupe(u8, text)) catch continue;
        try walk(&it, a, parsed, &list, 0);
    }
    t0.stop(io, &s, 0);
    s.procs = list.items.len;

    // The definitions, with no clock.
    const procs = try a.alloc(?*interp.Proc, list.items.len);
    for (list.items, procs, 0..) |b, *p, k| {
        p.* = null;
        const pname = try std.fmt.allocPrint(a, "::cb{d}", .{k});
        const words = [_]value.Value{ .{ .str = "proc" }, .{ .str = pname }, b.args, b.body };
        const text = it.str(try value.newList(it.alloc(), &words)) catch continue;
        _ = it.eval(text) catch continue;
        const c = it.findCommand(pname) orelse continue;
        switch (c.impl) {
            .proc => |x| p.* = x,
            else => {},
        }
    }

    // Body parse.
    t0 = Mark.start(io);
    for (procs) |p| if (p) |x| {
        if (x.script == null) x.script = it.compile(it.str(x.body) catch continue) catch null;
    };
    t0.stop(io, &s, 1);

    // Bytecode.
    const codes = try a.alloc(?*vm.Code, procs.len);
    t0 = Mark.start(io);
    for (procs, codes) |p, *c| {
        c.* = null;
        const x = p orelse continue;
        const sc = x.script orelse continue;
        c.* = vm.compileProc(&it, x, sc) catch null;
    }
    t0.stop(io, &s, 2);

    // Tier 1, into an executable region.
    if (comptime tcl.jit.built) {
        const l = tcl.jit_layout.probe() orelse return s;
        var region = tcl.jit_mem.Region.init(1 << 30) orelse return s;
        defer region.deinit();
        t0 = Mark.start(io);
        for (codes) |c| if (c) |code| switch (tcl.jit_tier1.compile(gpa, &region, l, code, std.math.maxInt(usize), 0)) {
            .ok => |f| {
                s.compiled += 1;
                s.code_bytes += f.len;
            },
            else => {},
        };
        t0.stop(io, &s, 3);
        t0 = Mark.start(io);
        for (codes) |c| if (c) |code| {
            const o = (tcl.jit_tier1.assembleOnly(gpa, l, code, false) catch null) orelse continue;
            o.free(gpa);
        };
        t0.stop(io, &s, asm_only);
    }
    return s;
}

fn wasmRun(gpa: Allocator, io: Io, bytes: []const u8) !Sample {
    var s: Sample = .{};
    if (comptime !tcl.has_wasmrt) return s;
    const mod = tcl.wasmrt_module;
    var diag: mod.Diag = .{};
    var t0 = Mark.start(io);
    const m = mod.decode(gpa, bytes, &diag) catch |e| {
        std.debug.print("decode: {s} at {d}: {s}\n", .{ @errorName(e), diag.offset, diag.msg });
        return e;
    };
    defer m.deinit();
    t0.stop(io, &s, 0);
    s.procs = m.funcs.len;
    if (comptime tcl.wasmrt_jit.supported) {
        const used = tcl.wasmrt_jit_rt.region().used;
        t0 = Mark.start(io);
        const c = tcl.wasmrt_jit.compile(gpa, m) catch null;
        t0.stop(io, &s, 3);
        if (c) |code| {
            s.compiled = m.funcs.len;
            s.code_bytes = tcl.wasmrt_jit_rt.region().used - used;
            m.jit = @ptrCast(code);
        }
    }
    return s;
}
