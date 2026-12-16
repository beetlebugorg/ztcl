//! The driver of tier 1: verify, assemble, and copy one function.
//!
//! The verifier gives the static depth of each instruction, the
//! templates of `tier1_x64.zig` or `tier1_a64.zig` make the bytes, and
//! the executable
//! region gets a copy. The record of the function (`Fn`) lives outside
//! the heap and outside the executable pages. It has the offset of the
//! code of each instruction and the depth of each instruction, so
//! `jit.enter` can check an entry. Each failure gives null, and the
//! `Code` then stays in the interpreter.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const vm = @import("../vm.zig");
const verify = @import("verify.zig");
const layout = @import("layout.zig");
const mem = @import("mem.zig");

/// True on arm64: the templates and the assembler of arm64.
pub const arm = builtin.cpu.arch == .aarch64;
const templates = if (arm) @import("tier1_a64.zig") else @import("tier1_x64.zig");
const Asm = if (arm) @import("a64.zig").Asm else @import("x64.zig").Asm;
const helpers = @import("helpers.zig");

const Allocator = std.mem.Allocator;

pub const no_entry = templates.no_entry;
pub const status_done = templates.status_done;
pub const status_error = templates.status_error;
pub const status_exit = templates.status_exit;

/// A compiled function.
pub const Fn = struct {
    /// The first byte of the function in the executable region.
    base: [*]const u8,
    len: u32,
    /// The offset of the code of each instruction, or `no_entry`.
    entries: []u32,
    /// The stack depth before each instruction.
    depth: []const u16,
    /// The loop heads of the verifier, and a pass counter and a record
    /// of tier 2 for each one. Empty when tier 2 is off. One more counter
    /// after the pass counters serves the stress mode of tier 2. Then one
    /// count of the passes in tier 2 for each loop head.
    heads: []const u32 = &.{},
    /// The place in `stress_counts` of the stress counter.
    stress_at: u8 = 0,
    counters: []u32 = &.{},
    loops: []Loop = &.{},
    /// A checksum of the bytes, for the stress mode of `jit.zig`.
    sum: u64 = 0,
    /// True when stress mode 4 or 8 was on at the compile: `jit.enter`
    /// then runs the checks of those modes.
    enter_stress: bool = false,
    /// The helper table of the `Code`, and the least count of frame
    /// entries for an entry: 0 for a named `Code`. `jit.enter` reads
    /// them, so a proc call has no test of `named`.
    helpers: [*]const *const anyopaque,
    min_vars: u32 = 0,
    /// The tier 2 code of the whole body (docs/dev/tier2-procs.md), and
    /// the count of direct calls before its compile (`jit.bodyTick`).
    body: Loop = .{},
    body_wait: u32 = 0,

    /// The bytes of the executable pages of the function.
    pub fn pages(f: *const Fn, page: usize) usize {
        return std.mem.alignForward(usize, f.len, page);
    }

    /// The bytes of the record.
    pub fn bytes(f: *const Fn) usize {
        return @sizeOf(Fn) + f.entries.len * @sizeOf(u32) + f.depth.len * @sizeOf(u16) + f.heads.len * (2 * @sizeOf(u32) + @sizeOf(Loop)) + f.counters.len;
    }

    pub fn free(f: *Fn, a: Allocator) void {
        a.free(f.entries);
        a.free(f.depth);
        a.free(f.heads);
        a.free(f.counters);
        a.free(f.loops);
        a.destroy(f);
    }
};

/// The tier 2 state of one loop head.
pub const Loop = struct {
    /// The entry of the tier 2 code, in the executable region.
    code: ?[*]const u8 = null,
    tried: bool = false,
    /// The exits of failed guards that the stress mode did not force.
    exits: u8 = 0,
    /// The compiles of this loop after a failed compile or a drop for
    /// its exits (`jit.max_retries`).
    retries: u8 = 0,
    /// True when the code counts its passes: a loop with calls.
    counts: bool = false,
    /// The entries into the tier 2 code.
    entries: u32 = 0,
    /// The bytes of the tier 2 code, and their checksum for stress mode 4.
    len: u32 = 0,
    sum: u64 = 0,
};

/// The counts of the stress schedule of tier 2: the Nth check of a guard
/// fails, for each N in turn.
pub const stress_counts = [_]u32{ 3, 7, 13 };

/// The result of one compile.
pub const Result = union(enum) {
    ok: *Fn,
    /// The verifier, the assembler, or an allocation failed.
    failed,
    /// The JIT memory limit is reached.
    full,
    /// A system call of the region failed.
    stopped,
};

/// Compiles `code`. `budget` is the bytes left below the JIT memory
/// limit. The function and its record use `pages(f) + f.bytes()`.
/// `tier2_count` is the count of passes of a loop before tier 2 compiles
/// it, or 0 when tier 2 is off.
pub fn compile(a: Allocator, region: *mem.Region, l: layout.Layout, code: *const vm.Code, budget: usize, tier2_count: u32) Result {
    const tier2 = tier2_count != 0;
    var s = Asm.init(a);
    defer s.deinit();
    const g = generate(a, &s, l, code, tier2) orelse return .failed;
    const info = g.info;
    const entries = g.entries;
    var keep_depth = false;
    defer {
        a.free(info.reachable);
        a.free(info.loop_heads);
        if (!keep_depth) a.free(info.depth);
    }
    var keep_entries = false;
    defer if (!keep_entries) a.free(entries);
    const nh = if (tier2) info.loop_heads.len else 0;
    const heads = a.dupe(u32, info.loop_heads[0..nh]) catch return .failed;
    var keep_heads = false;
    defer if (!keep_heads) a.free(heads);
    const counters = a.alloc(u32, if (tier2) 2 * nh + 1 else 0) catch return .failed;
    defer if (!keep_heads) a.free(counters);
    @memset(counters, tier2_count);
    if (tier2) {
        counters[nh] = stress_counts[0];
        @memset(counters[nh + 1 ..], 0);
    }
    const loops = a.alloc(Loop, nh) catch return .failed;
    defer if (!keep_heads) a.free(loops);
    @memset(loops, .{});
    const pages = std.mem.alignForward(usize, s.bytes().len, region.page);
    const data = @sizeOf(Fn) + entries.len * @sizeOf(u32) + info.depth.len * @sizeOf(u16) + nh * (2 * @sizeOf(u32) + @sizeOf(Loop));
    if (pages + data > budget) return .full;
    const f = a.create(Fn) catch return .failed;
    const placed = region.append(s.bytes()) orelse {
        a.destroy(f);
        return if (region.stopped) .stopped else .full;
    };
    f.* = .{
        .base = placed.ptr,
        .len = @intCast(placed.len),
        .entries = entries,
        .depth = info.depth,
        .heads = heads,
        .counters = counters,
        .loops = loops,
        .helpers = helpers.tableFor(code),
        .min_vars = if (code.named) 0 else @intCast(code.names.len),
    };
    keep_heads = true;
    keep_entries = true;
    keep_depth = true;
    return .{ .ok = f };
}

/// The verifier facts and the entries of one assembled `Code`.
const Generated = struct { info: verify.Info, entries: []u32 };

/// Verifies `code` and assembles it into `s`: the one step of the bytes
/// of tier 1, for the JIT (`compile`) and for the AOT target
/// (`assembleOnly`). Null when the verifier or the templates refuse the
/// code, or an allocation fails.
fn generate(a: Allocator, s: *Asm, l: layout.Layout, code: *const vm.Code, tier2: bool) ?Generated {
    var info = (verify.verify(a, code) catch return null) orelse return null;
    const entries = a.alloc(u32, code.ins.len) catch {
        freeInfo(a, info);
        return null;
    };
    templates.assemble(a, s, code, &info, l, entries, tier2) catch {
        a.free(entries);
        freeInfo(a, info);
        return null;
    };
    return .{ .info = info, .entries = entries };
}

fn freeInfo(a: Allocator, info: verify.Info) void {
    a.free(info.reachable);
    a.free(info.loop_heads);
    a.free(info.depth);
}

/// The bytes and the entries of the tier 1 code of `code`, with no
/// region (`aot.zig`). Null when `generate` refuses the code.
pub fn assembleOnly(a: Allocator, l: layout.Layout, code: *const vm.Code, tier2: bool) Allocator.Error!?@import("aot.zig").Out {
    var s = Asm.init(a);
    defer s.deinit();
    const g = generate(a, &s, l, code, tier2) orelse return null;
    freeInfo(a, g.info);
    errdefer a.free(g.entries);
    return .{ .bytes = try a.dupe(u8, s.bytes()), .entries = g.entries };
}
