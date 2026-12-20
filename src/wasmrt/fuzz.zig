//! The differential fuzzer of the wasm JIT: random valid modules, run in
//! the interpreter and in the JIT, with the same arguments.
//!
//! The generator writes functions of the type (i32 i32 i64) -> i64 from
//! a typed expression grammar: integer and float arithmetic (with the
//! divisions and conversions that trap), compares, selects, blocks, ifs,
//! bounded loops with `br_if`, loads and stores near the end of memory,
//! `memory.grow`, and calls to the earlier functions. Each run compares
//! the results, the trap, the compute units left, and the bytes of
//! memory. A budget of compute units below the need of a call checks
//! that both tiers stop at the same point.
//!
//! With `-simd 1`, each function also has a v128 local, and the grammar
//! has v128 expressions of each SIMD instruction (and of the relaxed SIMD
//! of the engine), with float lanes of NaN payloads, infinities, zeros of
//! both signs, and the limits of the conversions. An expression gives an
//! i64 through a lane, a bitmask, or a store.
//!
//! Usage: wasm-fuzz ?-seed N? ?-count N? ?-guard 1? ?-simd 1? ?-save 1?
//! (`-save 1` writes each module with a difference to
//! wasm-fuzz-SEED-N.wasm.)
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const wasm_out = @import("../wasm_out.zig");

const Gen = struct {
    r: std.Random,
    out: *std.ArrayList(u8),
    a: std.mem.Allocator,
    nfuncs: u32,
    loops: u32 = 0,
    simd: bool = false,

    fn b(g: *Gen, x: u8) !void {
        try g.out.append(g.a, x);
    }

    fn uleb(g: *Gen, v: u64) !void {
        try wasm_out.uleb(g.out, g.a, v);
    }

    fn sleb(g: *Gen, v: i64) !void {
        try wasm_out.sleb(g.out, g.a, v);
    }

    fn interesting(g: *Gen) i64 {
        const vals = [_]i64{ 0, 1, -1, 2, 7, 31, 32, 63, 64, 0x7fffffff, -0x80000000, 0xffffffff, 65535, 65532, std.math.maxInt(i64), std.math.minInt(i64) };
        if (g.r.boolean()) return vals[g.r.uintLessThan(usize, vals.len)];
        return g.r.int(i64);
    }

    fn addr(g: *Gen) !void {
        // An address near the end of one or two pages, or a computed one.
        if (g.r.uintLessThan(u8, 3) == 0) {
            try g.i32_(2);
            try g.b(0x41);
            try g.sleb(0x1ffff);
            try g.b(0x71);
        } else {
            try g.b(0x41);
            try g.sleb(@intCast(g.r.intRangeAtMost(i64, 65500, 65540)));
        }
    }

    fn i32_(g: *Gen, depth: u32) anyerror!void {
        if (depth == 0) return g.leafI32();
        switch (g.r.uintLessThan(u8, 14)) {
            0, 1 => {
                try g.i32_(depth - 1);
                try g.i32_(depth - 1);
                try g.b(@intCast(0x6a + g.r.uintLessThan(u8, 15)));
            },
            2 => {
                try g.i64_(depth - 1);
                try g.i64_(depth - 1);
                try g.b(@intCast(0x51 + g.r.uintLessThan(u8, 10)));
            },
            3 => {
                try g.i32_(depth - 1);
                try g.i32_(depth - 1);
                try g.b(@intCast(0x46 + g.r.uintLessThan(u8, 10)));
            },
            4 => {
                try g.i64_(depth - 1);
                try g.b(0xa7);
            },
            5 => {
                try g.addr();
                const ops = [_]u8{ 0x28, 0x2c, 0x2d, 0x2e, 0x2f };
                try g.b(ops[g.r.uintLessThan(usize, ops.len)]);
                try g.b(0);
                try g.uleb(g.r.uintLessThan(u32, 8));
            },
            6 => {
                try g.i32_(depth - 1);
                try g.i32_(depth - 1);
                try g.i32_(depth - 1);
                try g.b(0x1b);
            },
            7 => {
                try g.b(0x02);
                try g.b(0x7f);
                try g.i32_(depth - 1);
                try g.i32_(depth - 1);
                try g.b(0x0d);
                try g.b(0);
                try g.b(0x1a);
                try g.i32_(depth - 1);
                try g.b(0x0b);
            },
            8 => {
                try g.i32_(depth - 1);
                try g.b(0x04);
                try g.b(0x7f);
                try g.i32_(depth - 1);
                try g.b(0x05);
                try g.i32_(depth - 1);
                try g.b(0x0b);
            },
            9 => {
                try g.i32_(depth - 1);
                try g.b(@intCast(0x67 + g.r.uintLessThan(u8, 3)));
            },
            10 => {
                try g.i32_(depth - 1);
                try g.b(@intCast(0xc0 + g.r.uintLessThan(u8, 2)));
            },
            11 => {
                try g.i32_(depth - 1);
                try g.b(0x22);
                try g.b(3);
            },
            12 => {
                try g.f64_(depth - 1);
                if (g.r.boolean()) {
                    try g.b(0xfc);
                    try g.b(2);
                } else try g.b(0xaa);
            },
            else => {
                try g.b(0x41);
                try g.sleb(g.r.intRangeAtMost(i64, 0, 2));
                try g.b(0x40);
                try g.b(0);
            },
        }
    }

    fn leafI32(g: *Gen) !void {
        switch (g.r.uintLessThan(u8, 3)) {
            0 => {
                try g.b(0x20);
                try g.b(g.r.uintLessThan(u8, 2));
            },
            1 => {
                try g.b(0x20);
                try g.b(3);
            },
            else => {
                try g.b(0x41);
                try g.sleb(@as(i32, @truncate(g.interesting())));
            },
        }
    }

    fn i64_(g: *Gen, depth: u32) anyerror!void {
        if (depth == 0) {
            if (g.r.boolean()) {
                try g.b(0x20);
                try g.b(if (g.r.boolean()) 2 else 4);
            } else {
                try g.b(0x42);
                try g.sleb(g.interesting());
            }
            return;
        }
        switch (g.r.uintLessThan(u8, if (g.simd) 14 else 10)) {
            10, 11, 12 => return g.fromV128(depth - 1),
            13 => {
                try g.addr();
                try g.v128_(depth - 1);
                try g.fd(11);
                try g.b(0);
                try g.uleb(g.r.uintLessThan(u32, 8));
                try g.i64_(depth - 1);
            },
            0, 1, 2 => {
                try g.i64_(depth - 1);
                try g.i64_(depth - 1);
                try g.b(@intCast(0x7c + g.r.uintLessThan(u8, 15)));
            },
            3 => {
                try g.i32_(depth - 1);
                try g.b(if (g.r.boolean()) 0xac else 0xad);
            },
            4 => {
                try g.addr();
                const ops = [_]u8{ 0x29, 0x30, 0x31, 0x32, 0x33, 0x34, 0x35 };
                try g.b(ops[g.r.uintLessThan(usize, ops.len)]);
                try g.b(0);
                try g.uleb(g.r.uintLessThan(u32, 8));
            },
            5 => if (g.loops < 2) {
                // local 3 counts down from a small number.
                g.loops += 1;
                defer g.loops -= 1;
                try g.b(0x41);
                try g.sleb(g.r.intRangeAtMost(i64, 0, 12));
                try g.b(0x21);
                try g.b(3);
                try g.b(0x03);
                try g.b(0x40);
                try g.b(0x20);
                try g.b(4);
                try g.i64_(depth - 1);
                try g.b(0x7c);
                try g.b(0x21);
                try g.b(4);
                try g.b(0x20);
                try g.b(3);
                try g.b(0x41);
                try g.b(1);
                try g.b(0x6b);
                try g.b(0x22);
                try g.b(3);
                try g.b(0x0d);
                try g.b(0);
                try g.b(0x0b);
                try g.b(0x20);
                try g.b(4);
            } else try g.i64_(0),
            6 => if (g.nfuncs > 0) {
                try g.i32_(depth - 1);
                try g.i32_(depth - 1);
                try g.i64_(depth - 1);
                try g.b(0x10);
                try g.uleb(g.r.uintLessThan(u32, g.nfuncs));
            } else try g.i64_(0),
            7 => {
                try g.f64_(depth - 1);
                if (g.r.boolean()) try g.b(0xbd) else {
                    try g.b(0xfc);
                    try g.b(6);
                }
            },
            8 => {
                try g.addr();
                try g.i64_(depth - 1);
                try g.b(0x37);
                try g.b(0);
                try g.b(0);
                try g.i64_(depth - 1);
            },
            else => {
                try g.i64_(depth - 1);
                try g.b(@intCast(0x79 + g.r.uintLessThan(u8, 3)));
            },
        }
    }

    fn fd(g: *Gen, sub: u32) !void {
        try g.b(0xfd);
        try g.uleb(sub);
    }

    fn pick(g: *Gen, comptime list: []const [2]u16) u16 {
        var n: u32 = 0;
        for (list) |r| n += r[1] - r[0] + 1;
        var i = g.r.uintLessThan(u32, n);
        for (list) |r| {
            const w: u32 = r[1] - r[0] + 1;
            if (i < w) return @intCast(r[0] + i);
            i -= w;
        }
        unreachable;
    }

    const unary_ops = [_][2]u16{ .{ 77, 77 }, .{ 94, 98 }, .{ 103, 106 }, .{ 116, 117 }, .{ 122, 122 }, .{ 124, 129 }, .{ 135, 138 }, .{ 148, 148 }, .{ 160, 161 }, .{ 167, 170 }, .{ 192, 193 }, .{ 199, 202 }, .{ 224, 225 }, .{ 227, 227 }, .{ 236, 237 }, .{ 239, 239 }, .{ 248, 255 }, .{ 0x101, 0x104 } };
    const binary_ops = [_][2]u16{ .{ 14, 14 }, .{ 35, 76 }, .{ 78, 81 }, .{ 101, 102 }, .{ 110, 115 }, .{ 118, 121 }, .{ 123, 123 }, .{ 130, 130 }, .{ 133, 134 }, .{ 142, 147 }, .{ 149, 153 }, .{ 155, 159 }, .{ 174, 174 }, .{ 177, 177 }, .{ 181, 186 }, .{ 188, 191 }, .{ 206, 206 }, .{ 209, 209 }, .{ 213, 223 }, .{ 228, 235 }, .{ 240, 247 }, .{ 0x100, 0x100 }, .{ 0x10d, 0x112 } };
    const ternary_ops = [_][2]u16{ .{ 82, 82 }, .{ 0x105, 0x10c }, .{ 0x113, 0x113 } };
    const shift_ops = [_][2]u16{ .{ 107, 109 }, .{ 139, 141 }, .{ 171, 173 }, .{ 203, 205 } };
    const to_i32_ops = [_][2]u16{ .{ 83, 83 }, .{ 99, 100 }, .{ 131, 132 }, .{ 163, 164 }, .{ 195, 196 } };

    /// A lane of a float or an integer: NaN payloads, both zeros, the
    /// infinities, and the limits of the conversions.
    fn lane32(g: *Gen) u32 {
        const vals = [_]u32{ 0x7fc00000, 0xffc00000, 0x7fa00001, 0xff812345, 0x7f800000, 0xff800000, 0, 0x80000000, 0x3f800000, 0xbfc00000, 0x40200000, 0x4f000000, 0x4f800000, 0xcf000000, 0x4effffff, 0x7f7fffff, 0x00000001, 0x3f000000, 0xbf000000, 0x40400000, 0xffffffff, 0x7fffffff, 0x8000, 0x7fff, 0x80, 0xff };
        if (g.r.uintLessThan(u8, 3) != 0) return vals[g.r.uintLessThan(usize, vals.len)];
        return g.r.int(u32);
    }

    fn lane64(g: *Gen) u64 {
        const vals = [_]u64{ 0x7ff8000000000000, 0xfff8000000000000, 0x7ff4000000000001, 0xfff0000012345678, 0x7ff0000000000000, 0xfff0000000000000, 0, 0x8000000000000000, 0x3ff0000000000000, 0xbff8000000000000, 0x41e0000000000000, 0x41efffffffe00000, 0x41f0000000000000, 0xc1e0000000200000, 0x41dfffffffc00000, 0x3fe0000000000000, 0x4004000000000000, 0xffffffffffffffff };
        if (g.r.uintLessThan(u8, 3) != 0) return vals[g.r.uintLessThan(usize, vals.len)];
        return g.r.int(u64);
    }

    fn v128Const(g: *Gen) !void {
        try g.fd(12);
        var v: [16]u8 = undefined;
        switch (g.r.uintLessThan(u8, 3)) {
            0 => for (0..4) |i| std.mem.writeInt(u32, v[4 * i ..][0..4], g.lane32(), .little),
            1 => for (0..2) |i| std.mem.writeInt(u64, v[8 * i ..][0..8], g.lane64(), .little),
            else => g.r.bytes(&v),
        }
        try g.out.appendSlice(g.a, &v);
    }

    /// An f32 from the grammar: a demoted f64 or the bits of an i32.
    fn f32_(g: *Gen, depth: u32) anyerror!void {
        if (g.r.boolean()) {
            try g.f64_(depth);
            try g.b(0xb6);
        } else {
            try g.i32_(depth);
            try g.b(0xbe);
        }
    }

    fn v128_(g: *Gen, depth: u32) anyerror!void {
        if (depth == 0) {
            switch (g.r.uintLessThan(u8, 3)) {
                0 => {
                    try g.b(0x20);
                    try g.b(5);
                },
                else => try g.v128Const(),
            }
            return;
        }
        switch (g.r.uintLessThan(u8, 16)) {
            0, 1, 2 => {
                try g.v128_(depth - 1);
                try g.v128_(depth - 1);
                try g.fd(g.pick(&binary_ops));
            },
            3, 4 => {
                try g.v128_(depth - 1);
                try g.fd(g.pick(&unary_ops));
            },
            5 => {
                try g.v128_(depth - 1);
                try g.v128_(depth - 1);
                try g.v128_(depth - 1);
                try g.fd(g.pick(&ternary_ops));
            },
            6 => {
                try g.v128_(depth - 1);
                if (g.r.boolean()) {
                    try g.b(0x41);
                    try g.sleb(g.r.intRangeAtMost(i64, -2, 70));
                } else try g.i32_(depth - 1);
                try g.fd(g.pick(&shift_ops));
            },
            7 => {
                // splat
                const sub = 15 + g.r.uintLessThan(u32, 6);
                switch (sub) {
                    15, 16, 17 => try g.i32_(depth - 1),
                    18 => try g.i64_(depth - 1),
                    19 => try g.f32_(depth - 1),
                    else => try g.f64_(depth - 1),
                }
                try g.fd(sub);
            },
            8 => {
                // replace_lane
                const shapes = [_]struct { u32, u8 }{ .{ 23, 16 }, .{ 26, 8 }, .{ 28, 4 }, .{ 30, 2 }, .{ 32, 4 }, .{ 34, 2 } };
                const sh = shapes[g.r.uintLessThan(usize, shapes.len)];
                try g.v128_(depth - 1);
                switch (sh[0]) {
                    23, 26, 28 => try g.i32_(depth - 1),
                    30 => try g.i64_(depth - 1),
                    32 => try g.f32_(depth - 1),
                    else => try g.f64_(depth - 1),
                }
                try g.fd(sh[0]);
                try g.b(g.r.uintLessThan(u8, sh[1]));
            },
            9 => {
                try g.v128_(depth - 1);
                try g.v128_(depth - 1);
                try g.fd(13);
                for (0..16) |_| try g.b(g.r.uintLessThan(u8, 32));
            },
            10 => {
                // The loads: the whole v128, extend, splat, zero.
                try g.addr();
                const subs = [_]u32{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 92, 93 };
                try g.fd(subs[g.r.uintLessThan(usize, subs.len)]);
                try g.b(0);
                try g.uleb(g.r.uintLessThan(u32, 8));
            },
            11 => {
                const i = g.r.uintLessThan(u32, 4);
                try g.addr();
                try g.v128_(depth - 1);
                try g.fd(84 + i);
                try g.b(0);
                try g.uleb(g.r.uintLessThan(u32, 8));
                try g.b(g.r.uintLessThan(u8, @as(u8, 16) >> @intCast(i)));
            },
            12 => {
                try g.v128_(depth - 1);
                try g.b(0x22);
                try g.b(5);
            },
            13 => {
                try g.v128_(depth - 1);
                try g.v128_(depth - 1);
                try g.i32_(depth - 1);
                try g.b(0x1b);
            },
            14 => {
                // A lane of memory from a v128, then the v128.
                const i = g.r.uintLessThan(u32, 4);
                try g.addr();
                try g.v128_(depth - 1);
                try g.b(0x22);
                try g.b(5);
                try g.fd(88 + i);
                try g.b(0);
                try g.uleb(g.r.uintLessThan(u32, 8));
                try g.b(g.r.uintLessThan(u8, @as(u8, 16) >> @intCast(i)));
                try g.b(0x20);
                try g.b(5);
            },
            else => try g.v128_(0),
        }
    }

    /// An i64 from a v128: a lane, with the bits of a float lane, or an
    /// i32 of any_true, all_true, or bitmask.
    fn fromV128(g: *Gen, depth: u32) anyerror!void {
        try g.v128_(depth);
        switch (g.r.uintLessThan(u8, 8)) {
            0 => {
                try g.fd(29);
                try g.b(g.r.uintLessThan(u8, 2));
            },
            1 => {
                try g.fd(33);
                try g.b(g.r.uintLessThan(u8, 2));
                try g.b(0xbd);
            },
            2 => {
                try g.fd(31);
                try g.b(g.r.uintLessThan(u8, 4));
                try g.b(0xbc);
                try g.b(0xad);
            },
            3 => {
                const subs = [_]struct { u32, u8 }{ .{ 21, 16 }, .{ 22, 16 }, .{ 24, 8 }, .{ 25, 8 }, .{ 27, 4 } };
                const sh = subs[g.r.uintLessThan(usize, subs.len)];
                try g.fd(sh[0]);
                try g.b(g.r.uintLessThan(u8, sh[1]));
                try g.b(0xac);
            },
            else => {
                try g.fd(g.pick(&to_i32_ops));
                try g.b(0xad);
            },
        }
    }

    fn f64_(g: *Gen, depth: u32) anyerror!void {
        if (depth == 0) {
            try g.i64_(0);
            try g.b(if (g.r.boolean()) 0xb9 else 0xbf);
            return;
        }
        switch (g.r.uintLessThan(u8, 4)) {
            0, 1 => {
                try g.f64_(depth - 1);
                try g.f64_(depth - 1);
                try g.b(@intCast(0xa0 + g.r.uintLessThan(u8, 7)));
            },
            2 => {
                try g.f64_(depth - 1);
                try g.b(@intCast(0x99 + g.r.uintLessThan(u8, 7)));
            },
            else => {
                try g.i32_(depth - 1);
                try g.b(0xb7);
            },
        }
    }
};

fn section(out: *std.ArrayList(u8), a: std.mem.Allocator, id: u8, body: []const u8) !void {
    try out.append(a, id);
    var g: Gen = .{ .r = undefined, .out = out, .a = a, .nfuncs = 0 };
    try g.uleb(body.len);
    try out.appendSlice(a, body);
}

/// A module of `n` functions of the type (i32 i32 i64) -> i64.
fn module(a: std.mem.Allocator, r: std.Random, n: u32, simd: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "\x00asm\x01\x00\x00\x00");
    try section(&out, a, 1, "\x01\x60\x03\x7f\x7f\x7e\x01\x7e");
    var funcs: std.ArrayList(u8) = .empty;
    var g0: Gen = .{ .r = r, .out = &funcs, .a = a, .nfuncs = 0 };
    try g0.uleb(n);
    for (0..n) |_| try funcs.append(a, 0);
    try section(&out, a, 3, funcs.items);
    try section(&out, a, 5, "\x01\x01\x01\x03");
    var ex: std.ArrayList(u8) = .empty;
    var ge: Gen = .{ .r = r, .out = &ex, .a = a, .nfuncs = 0 };
    try ge.uleb(n);
    for (0..n) |i| {
        try ex.append(a, 2);
        try ex.append(a, 'f');
        try ex.append(a, @intCast('a' + i));
        try ex.append(a, 0);
        try ge.uleb(i);
    }
    try section(&out, a, 7, ex.items);
    var code: std.ArrayList(u8) = .empty;
    var gc: Gen = .{ .r = r, .out = &code, .a = a, .nfuncs = 0 };
    try gc.uleb(n);
    for (0..n) |i| {
        var body: std.ArrayList(u8) = .empty;
        var g: Gen = .{ .r = r, .out = &body, .a = a, .nfuncs = @intCast(i), .simd = simd };
        if (simd) {
            try body.appendSlice(a, "\x03\x01\x7f\x01\x7e\x01\x7b");
        } else {
            try body.appendSlice(a, "\x02\x01\x7f\x01\x7e");
        }
        try g.i64_(g.r.intRangeAtMost(u32, 1, 6));
        try body.append(a, 0x0b);
        try gc.uleb(body.items.len);
        try code.appendSlice(a, body.items);
    }
    try section(&out, a, 10, code.items);
    return out.items;
}

const Outcome = struct { trap: ?anyerror, result: u64, units: u64, mem: u64 };

fn runOne(gpa: std.mem.Allocator, m: *const mod.Module, jit: bool, f: u32, args: [3]u64, units: u64) !Outcome {
    var s = exec.Store.init(gpa);
    s.fixUnits();
    defer s.deinit();
    s.jit_on = jit and s.jit_on;
    const inst = try s.instantiate(m, &.{});
    s.own_units = units;
    var res: [1]u64 = .{0};
    var trap: ?anyerror = null;
    s.invoke(inst.funcs[f], &args, &res) catch |e| {
        trap = e;
    };
    return .{ .trap = trap, .result = if (trap == null) res[0] else 0, .units = s.own_units, .mem = std.hash.Wyhash.hash(0, inst.mems[0].bytes) };
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seed: u64 = 1;
    var count: u64 = 200;
    var simd = false;
    var save = false;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const v = try std.fmt.parseInt(u64, args[i + 1], 10);
        if (std.mem.eql(u8, args[i], "-seed")) seed = v else if (std.mem.eql(u8, args[i], "-count")) count = v else if (std.mem.eql(u8, args[i], "-simd")) simd = v != 0 else if (std.mem.eql(u8, args[i], "-save")) save = v != 0 else if (std.mem.eql(u8, args[i], "-guard") and v != 0) {
            if (!@import("guard.zig").enable()) std.debug.print("wasm-fuzz: no guard pages here\n", .{});
        }
    }
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var runs: u64 = 0;
    var bad: u64 = 0;
    var trapped: u64 = 0;
    for (0..count) |n| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const bytes = try module(arena.allocator(), r, 1 + r.uintLessThan(u32, 6), simd);
        var diag: mod.Diag = .{};
        const m = mod.decode(gpa, bytes, &diag) catch |e| {
            std.debug.print("module {d}: the generator wrote an invalid module: {s}: {s} at {d}\n", .{ n, @errorName(e), diag.msg, diag.offset });
            bad += 1;
            continue;
        };
        defer m.deinit();
        for (0..m.funcs.len) |f| {
            for (0..8) |_| {
                const a3 = [3]u64{ r.int(u32) % 70000, r.int(u32), r.int(u64) };
                const units: u64 = if (r.uintLessThan(u8, 4) == 0) r.uintLessThan(u64, 40) else 1_000_000;
                const x = try runOne(gpa, m, false, @intCast(f), a3, units);
                const y = try runOne(gpa, m, true, @intCast(f), a3, units);
                runs += 1;
                if (x.trap != null) trapped += 1;
                if (x.trap != y.trap or x.result != y.result or x.units != y.units or x.mem != y.mem) {
                    bad += 1;
                    if (save) {
                        var name_buf: [64]u8 = undefined;
                        const name = try std.fmt.bufPrint(&name_buf, "wasm-fuzz-{d}-{d}.wasm", .{ seed, n });
                        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = name, .data = bytes });
                    }
                    std.debug.print("DIFF seed {d} module {d} func {d}: interp {s} {x} units {d} / jit {s} {x} units {d}\n", .{ seed, n, f, if (x.trap) |e| @errorName(e) else "ok", x.result, x.units, if (y.trap) |e| @errorName(e) else "ok", y.result, y.units });
                }
            }
        }
    }
    std.debug.print("wasm-fuzz: {d} calls, {d} traps, {d} differences\n", .{ runs, trapped, bad });
    return if (bad == 0) 0 else 1;
}
