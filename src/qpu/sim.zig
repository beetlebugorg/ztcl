//! An emulator of the QPU, the shader processor of the VideoCore IV 3D
//! block, for the tests of the shader compiler (`gen.zig`). It runs the
//! words of a fragment shader for one batch of 16 pixels, the way the
//! hardware does: an add and a multiply in each instruction, the
//! accumulators r0 to r5, the register files A and B, the flags of each
//! lane, the uniforms, the general loads of the texture unit, and the
//! tile buffer.
//!
//! It decodes only what the compiler writes, and stops with an error on
//! any other word. It also checks the rules of the guide on the order of
//! instructions ("Summary of Instruction Restrictions"): a read of a
//! register of a file that the instruction before wrote, a wait on the
//! scoreboard in the first two instructions, a tile access before the
//! wait, and the reads of uniforms at the end. So a test that passes here
//! has no break of these rules on the board.
//!
//! The float operations are those of IEEE 754 single precision, rounded
//! to the nearest. `ftoi` truncates toward zero. The board test of the
//! blend (`v3d.blendTest`) checks these two rules on the hardware.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");

pub const lanes = 16;
pub const Vec = [lanes]u32;

pub const Error = error{
    /// A word that the emulator does not know.
    Decode,
    /// A break of a rule of the guide.
    Rule,
    /// A load outside the memory of the test.
    Memory,
    /// No end of the thread in the limit of instructions.
    Runaway,
};

/// A varying: what its read gives on each lane, and what the read puts in
/// r5 for the next instructions. The sum is the value.
pub const Varying = struct { part: Vec, constant: f32 };

/// The input of one batch, and its result in `color`.
pub const Batch = struct {
    /// The X and Y of the pixel of each lane.
    x: Vec,
    y: Vec,
    /// The color of the tile buffer at each pixel: the read gives it,
    /// and the write of the shader replaces it.
    color: Vec,
    /// The four colors of each pixel, for a tile buffer that keeps them:
    /// each read then gives the next, and `color` is only the result.
    samples: ?*const [4]Vec = null,
    uniforms: []const u32,
    /// The varyings of the triangle. The program reads all of them.
    vary: []const Varying = &.{},
    /// The memory of the general loads, at the bus address `mem_base`.
    mem: []const u8 = &.{},
    mem_base: u32 = 0,
    /// The lanes that the shader wrote.
    wrote: u16 = 0,
    /// The instructions that ran, the delay slots included.
    steps: u32 = 0,
    /// A text for the error, with the index of the instruction.
    why: []const u8 = "",
    at: usize = 0,
};

/// The most instructions of one run: a loop that does not end stops here.
const max_steps = 1 << 20;

const Flags = struct { z: bool = false, n: bool = false, c: bool = false };

const State = struct {
    a: [32]Vec = @splat(@splat(0)),
    b: [32]Vec = @splat(@splat(0)),
    acc: [6]Vec = @splat(@splat(0)),
    flags: [lanes]Flags = @splat(.{}),
    /// 1 + the instruction index of the last write of each register of
    /// the files, or 0, for the rule of the read after a write.
    a_at: [32]usize = @splat(0),
    b_at: [32]usize = @splat(0),
    uni: usize = 0,
    tmu: [8]Vec = undefined,
    tmu_n: usize = 0,
    waited: bool = false,
    vary: usize = 0,
    sample: usize = 0,
};

fn field(w: u64, comptime shift: u6, comptime bits: u7) u32 {
    return @intCast((w >> shift) & ((@as(u64, 1) << bits) - 1));
}

fn bad(b: *Batch, at: usize, why: []const u8, e: Error) Error {
    b.why = why;
    b.at = at;
    return e;
}

/// The float of the small immediate CODE, or the int.
pub fn smallImm(code: u32) ?u32 {
    return switch (code) {
        0...15 => code,
        16...31 => @bitCast(@as(i32, @intCast(code)) - 32),
        32...39 => @bitCast(std.math.ldexp(@as(f32, 1), @as(i32, @intCast(code - 32)))),
        40...47 => @bitCast(std.math.ldexp(@as(f32, 1), @as(i32, @intCast(code)) - 48)),
        else => null,
    };
}

fn f(v: u32) f32 {
    return @bitCast(v);
}

fn u(v: f32) u32 {
    return @bitCast(v);
}

fn ftoi(v: f32) u32 {
    if (std.math.isNan(v) or v >= 2147483648.0 or v < -2147483648.0) return 0;
    return @bitCast(@as(i32, @intFromFloat(@trunc(v))));
}

fn addOp(op: u32, x: u32, y: u32) ?u32 {
    const sx: i32 = @bitCast(x);
    const sy: i32 = @bitCast(y);
    const sh: u5 = @truncate(y);
    return switch (op) {
        @backingInt(enc.AddOp.fadd) => u(f(x) + f(y)),
        @backingInt(enc.AddOp.fsub) => u(f(x) - f(y)),
        @backingInt(enc.AddOp.fmin) => u(@min(f(x), f(y))),
        @backingInt(enc.AddOp.fmax) => u(@max(f(x), f(y))),
        @backingInt(enc.AddOp.ftoi) => ftoi(f(x)),
        @backingInt(enc.AddOp.itof) => u(@floatFromInt(sx)),
        @backingInt(enc.AddOp.add) => x +% y,
        @backingInt(enc.AddOp.sub) => x -% y,
        @backingInt(enc.AddOp.shr) => x >> sh,
        @backingInt(enc.AddOp.asr) => @bitCast(sx >> sh),
        @backingInt(enc.AddOp.ror) => std.math.rotr(u32, x, sh),
        @backingInt(enc.AddOp.shl) => x << sh,
        @backingInt(enc.AddOp.min) => @bitCast(@min(sx, sy)),
        @backingInt(enc.AddOp.max) => @bitCast(@max(sx, sy)),
        @backingInt(enc.AddOp.@"and") => x & y,
        @backingInt(enc.AddOp.@"or") => x | y,
        @backingInt(enc.AddOp.xor) => x ^ y,
        @backingInt(enc.AddOp.not) => ~x,
        @backingInt(enc.AddOp.clz) => @clz(x),
        else => null,
    };
}

fn mulOp(op: u32, x: u32, y: u32) ?u32 {
    return switch (op) {
        @backingInt(enc.MulOp.fmul) => u(f(x) * f(y)),
        @backingInt(enc.MulOp.mul24) => (x & 0xff_ffff) *% (y & 0xff_ffff),
        else => null,
    };
}

fn isFloat(op: u32) bool {
    return switch (op) {
        @backingInt(enc.AddOp.fadd), @backingInt(enc.AddOp.fsub), @backingInt(enc.AddOp.fmin), @backingInt(enc.AddOp.fmax), @backingInt(enc.AddOp.itof) => true,
        else => false,
    };
}

fn condOk(c: u32, fl: Flags) bool {
    return switch (c) {
        0 => false,
        1 => true,
        2 => fl.z,
        3 => !fl.z,
        4 => fl.n,
        5 => !fl.n,
        6 => fl.c,
        7 => !fl.c,
        else => unreachable,
    };
}

/// Runs the shader CODE on the batch B. Gives an error with `b.why` set
/// for a word it does not know or a break of a rule.
pub fn run(code: []const u64, b: *Batch) Error!void {
    var s: State = .{};
    var pc: usize = 0;
    var end_at: ?usize = null;
    const n = code.len;
    // A taken branch: the code goes on at `to` after the three delay
    // slots of the branch at `at`.
    var jump: ?struct { at: usize, to: usize } = null;
    while (pc < n) : (pc += 1) {
        if (jump) |j| if (pc == j.at + 4) {
            pc = j.to;
            jump = null;
            if (pc >= n) return bad(b, j.at, "a branch past the end", error.Decode);
        };
        const w = code[pc];
        b.steps += 1;
        if (b.steps > max_steps) return bad(b, pc, "too many steps", error.Runaway);
        const sig = field(w, 60, 4);
        if (end_at) |e| if (pc > e + 2) break;
        const last3 = if (end_at) |e| pc <= e + 2 else false;
        if (sig == @backingInt(enc.Sig.branch)) {
            if (end_at != null) return bad(b, pc, "a branch after the end of the thread", error.Rule);
            if (jump) |j| if (pc <= j.at + 3) return bad(b, pc, "a branch in the delay slots of a branch", error.Rule);
            if (field(w, 51, 1) != 1 or field(w, 50, 1) != 0) return bad(b, pc, "a branch that is not relative", error.Decode);
            const c = field(w, 52, 4);
            var all = true;
            var any = false;
            for (s.flags) |fl| {
                const on = switch (c >> 1) {
                    0, 1 => fl.z,
                    2, 3 => fl.n,
                    else => fl.c,
                };
                const want = c & 1 == 0;
                all = all and on == want;
                any = any or on == want;
            }
            const taken = switch (c) {
                15 => true,
                0, 1, 4, 5, 8, 9 => all,
                2, 3, 6, 7, 10, 11 => any,
                else => return bad(b, pc, "a branch condition", error.Decode),
            };
            if (taken) {
                const off: i32 = @bitCast(@as(u32, @truncate(w)));
                if (@rem(off, 8) != 0) return bad(b, pc, "a branch offset that is not a whole instruction", error.Decode);
                const to = @as(i64, @intCast(pc)) + 4 + @divExact(off, 8);
                if (to < 0) return bad(b, pc, "a branch before the start", error.Decode);
                jump = .{ .at = pc, .to = @intCast(to) };
            }
            continue;
        }
        if (field(w, 57, 3) != 0 or field(w, 56, 1) != 0 or field(w, 52, 4) != 0) return bad(b, pc, "pack or unpack", error.Decode);
        const cond_add = field(w, 49, 3);
        const cond_mul = field(w, 46, 3);
        const sf = field(w, 45, 1) == 1;
        const ws = field(w, 44, 1) == 1;
        const waddr_add = field(w, 38, 6);
        const waddr_mul = field(w, 32, 6);

        var add_res: Vec = undefined;
        var mul_res: Vec = undefined;
        var add_on = false;
        var mul_on = false;
        var new_r5: ?Vec = null;
        if (sig == @backingInt(enc.Sig.load_imm)) {
            const imm: u32 = @truncate(w);
            add_res = @splat(imm);
            mul_res = @splat(imm);
            add_on = true;
            mul_on = true;
        } else {
            const op_mul = field(w, 29, 3);
            const op_add = field(w, 24, 5);
            const raddr_a = field(w, 18, 6);
            const raddr_b = field(w, 12, 6);
            const small = sig == @backingInt(enc.Sig.small_imm);
            // The reads of this instruction.
            var ra: Vec = @splat(0);
            var rb: Vec = @splat(0);
            switch (raddr_a) {
                0...31 => {
                    if (s.a_at[raddr_a] != 0 and s.a_at[raddr_a] == b.steps) return bad(b, pc, "a read of file A after its write", error.Rule);
                    ra = s.a[raddr_a];
                },
                32 => {
                    if (last3) return bad(b, pc, "a uniform in the last three instructions", error.Rule);
                    if (s.uni >= b.uniforms.len) return bad(b, pc, "a uniform past the end", error.Rule);
                    ra = @splat(b.uniforms[s.uni]);
                    s.uni += 1;
                },
                35 => {
                    if (s.vary == b.vary.len) return bad(b, pc, "a varying past the end", error.Rule);
                    ra = b.vary[s.vary].part;
                    new_r5 = @splat(@bitCast(b.vary[s.vary].constant));
                    s.vary += 1;
                },
                41 => ra = b.x,
                39 => {},
                else => return bad(b, pc, "a read of file A", error.Decode),
            }
            if (small) {
                rb = @splat(smallImm(raddr_b) orelse return bad(b, pc, "a rotation", error.Decode));
            } else switch (raddr_b) {
                0...31 => {
                    if (s.b_at[raddr_b] != 0 and s.b_at[raddr_b] == b.steps) return bad(b, pc, "a read of file B after its write", error.Rule);
                    rb = s.b[raddr_b];
                },
                32 => {
                    if (raddr_a == 32) return bad(b, pc, "two reads of uniforms", error.Rule);
                    if (last3) return bad(b, pc, "a uniform in the last three instructions", error.Rule);
                    if (s.uni >= b.uniforms.len) return bad(b, pc, "a uniform past the end", error.Rule);
                    rb = @splat(b.uniforms[s.uni]);
                    s.uni += 1;
                },
                41 => rb = b.y,
                39 => {},
                else => return bad(b, pc, "a read of file B", error.Decode),
            }
            const mux = struct {
                fn get(st: *const State, m: u32, xa: *const Vec, xb: *const Vec) Vec {
                    return switch (m) {
                        0...5 => st.acc[m],
                        6 => xa.*,
                        else => xb.*,
                    };
                }
            };
            if (op_add != 0) {
                const x = mux.get(&s, field(w, 9, 3), &ra, &rb);
                const y = mux.get(&s, field(w, 6, 3), &ra, &rb);
                for (0..lanes) |l| add_res[l] = addOp(op_add, x[l], y[l]) orelse return bad(b, pc, "an add op", error.Decode);
                add_on = true;
            }
            if (op_mul != 0) {
                const x = mux.get(&s, field(w, 3, 3), &ra, &rb);
                const y = mux.get(&s, field(w, 0, 3), &ra, &rb);
                for (0..lanes) |l| mul_res[l] = mulOp(op_mul, x[l], y[l]) orelse return bad(b, pc, "a mul op", error.Decode);
                mul_on = true;
            }
            if (sf) {
                const res = if (add_on) add_res else mul_res;
                const fl = if (add_on) isFloat(op_add) else op_mul == @backingInt(enc.MulOp.fmul);
                for (0..lanes) |l| {
                    const v = res[l];
                    s.flags[l] = .{
                        .z = if (fl) (v & 0x7fff_ffff) == 0 else v == 0,
                        .n = (v >> 31) == 1,
                    };
                }
            }
        }

        if (new_r5) |v| s.acc[5] = v;

        // The signals.
        var tile_access = false;
        switch (sig) {
            @backingInt(enc.Sig.none), @backingInt(enc.Sig.small_imm), @backingInt(enc.Sig.load_imm) => {},
            @backingInt(enc.Sig.scoreboard_wait) => {
                if (pc < 2) return bad(b, pc, "a wait on the scoreboard in the first two instructions", error.Rule);
                s.waited = true;
            },
            @backingInt(enc.Sig.scoreboard_unlock) => {},
            @backingInt(enc.Sig.thread_end) => end_at = pc,
            @backingInt(enc.Sig.tmu0_load) => {
                if (s.tmu_n == 0) return bad(b, pc, "a load of r4 with no address", error.Rule);
                s.acc[4] = s.tmu[0];
                std.mem.copyForwards(Vec, s.tmu[0 .. s.tmu_n - 1], s.tmu[1..s.tmu_n]);
                s.tmu_n -= 1;
            },
            @backingInt(enc.Sig.color_load) => {
                tile_access = true;
                if (b.samples) |list| {
                    if (s.sample == list.len) return bad(b, pc, "a fifth sample", error.Rule);
                    s.acc[4] = list[s.sample];
                    s.sample += 1;
                } else s.acc[4] = b.color;
            },
            else => return bad(b, pc, "a signal", error.Decode),
        }

        // The writes: the add result to file A and the mul result to file
        // B, or the other way with `ws`.
        const W = struct { addr: u32, file_a: bool, res: *const Vec, cond: u32 };
        const writes = [2]W{
            .{ .addr = waddr_add, .file_a = !ws, .res = &add_res, .cond = cond_add },
            .{ .addr = waddr_mul, .file_a = ws, .res = &mul_res, .cond = cond_mul },
        };
        for (writes, 0..) |wr, k| {
            if (wr.addr == 39) continue;
            const on = if (k == 0) add_on else mul_on;
            if (!on) return bad(b, pc, "a write with no op", error.Decode);
            if (wr.cond == 0) continue;
            switch (wr.addr) {
                0...31 => {
                    if (end_at != null and end_at.? == pc) return bad(b, pc, "a write of a file at the end of the thread", error.Rule);
                    if (wr.addr == 14 and last3) return bad(b, pc, "register 14 at the end", error.Rule);
                    const reg = if (wr.file_a) &s.a[wr.addr] else &s.b[wr.addr];
                    for (0..lanes) |l| if (condOk(wr.cond, s.flags[l])) {
                        reg[l] = wr.res[l];
                    };
                    if (wr.file_a) s.a_at[wr.addr] = b.steps + 1 else s.b_at[wr.addr] = b.steps + 1;
                },
                32...35 => for (0..lanes) |l| if (condOk(wr.cond, s.flags[l])) {
                    s.acc[wr.addr - 32][l] = wr.res[l];
                },
                @backingInt(enc.Waddr.tlb_color_all) => {
                    tile_access = true;
                    for (0..lanes) |l| if (condOk(wr.cond, s.flags[l])) {
                        b.color[l] = wr.res[l];
                        b.wrote |= @as(u16, 1) << @intCast(l);
                    };
                },
                @backingInt(enc.Waddr.tmu0_s) => {
                    if (s.tmu_n == s.tmu.len) return bad(b, pc, "too many loads", error.Rule);
                    var v: Vec = undefined;
                    for (0..lanes) |l| {
                        const addr = wr.res[l] & ~@as(u32, 3);
                        if (addr < b.mem_base or addr - b.mem_base + 4 > b.mem.len) return bad(b, pc, "a load outside the memory", error.Memory);
                        v[l] = std.mem.readInt(u32, b.mem[addr - b.mem_base ..][0..4], .little);
                    }
                    s.tmu[s.tmu_n] = v;
                    s.tmu_n += 1;
                },
                else => return bad(b, pc, "a write address", error.Decode),
            }
        }
        if (tile_access and !s.waited) return bad(b, pc, "a tile access before the wait on the scoreboard", error.Rule);
    }
    if (end_at == null) return bad(b, n, "no end of the thread", error.Runaway);
    if (s.vary != b.vary.len) return bad(b, n, "a varying that the program does not read", error.Rule);
    if (b.samples != null and s.sample % 4 != 0) return bad(b, n, "a read of a part of the samples", error.Rule);
}

test "the emulator runs the fill shader" {
    const code = [_]u64{
        enc.nop(.none),
        enc.nop(.none),
        enc.nop(.scoreboard_wait),
        enc.mov(.thread_end, .tlb_color_all, .ra, .uniform),
        enc.nop(.none),
        enc.nop(.scoreboard_unlock),
    };
    var b: Batch = .{ .x = @splat(0), .y = @splat(0), .color = @splat(7), .uniforms = &.{0xff00ff00} };
    try run(&code, &b);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), b.color[5]);
    try std.testing.expectEqual(@as(u16, 0xffff), b.wrote);
}

test "the emulator finds a wait on the scoreboard at the start" {
    var b: Batch = .{ .x = @splat(0), .y = @splat(0), .color = @splat(0), .uniforms = &.{1} };
    const code = [_]u64{ enc.nop(.scoreboard_wait), enc.mov(.thread_end, .tlb_color_all, .ra, .uniform), enc.nop(.none), enc.nop(.scoreboard_unlock) };
    try std.testing.expectError(error.Rule, run(&code, &b));
}
