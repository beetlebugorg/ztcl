//! The constant expressions of the wasm engine. `constExpr` reads and
//! checks one at decode time with a stack of types: the constants, the
//! global reads, the integer add, sub, and mul of the extended constant
//! expressions, ref.null and ref.func, and the GC instructions that make
//! a struct, an array, or an i31, or convert between any and extern.
//! `ConstReader` gives its instructions again to `exec.zig`, which runs
//! them at instantiation.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const Reader = mod.Reader;
const Ctx = mod.Ctx;
const Diag = mod.Diag;
const DecodeError = mod.DecodeError;
const ConstExpr = mod.ConstExpr;
const ValType = mod.ValType;
const Field = mod.Field;
const TypeKind = mod.TypeKind;
const valSub = mod.valSub;
const isOpcode = mod.isOpcode;

/// Reads and checks a constant expression of type `want`. `nglobals` is
/// the count of globals that it can read.
pub fn constExpr(s: *Reader, c: *Ctx, want: ValType, nglobals: u32) DecodeError!ConstExpr {
    const begin = s.pos;
    var stack: [64]u32 = undefined;
    var n: usize = 0;
    while (true) {
        const at = s.base + s.pos;
        const b = try s.byte();
        switch (b) {
            0x0b => break,
            0x41 => {
                _ = try s.signed(32);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.i32);
                n += 1;
            },
            0x42 => {
                _ = try s.signed(64);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.i64);
                n += 1;
            },
            0x43, 0x44 => {
                _ = try s.take(if (b == 0x43) 4 else 8);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(if (b == 0x43) ValType.f32 else ValType.f64);
                n += 1;
            },
            0xfd => {
                if (try s.u32_() != 12) return c.invalid(at, "constant expression required");
                _ = try s.take(16);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.v128);
                n += 1;
                c.m.features.simd = true;
            },
            0xd0 => {
                const h = try s.heapType();
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.ref(true, h));
                n += 1;
            },
            0xd2 => {
                const f = try s.u32_();
                if (f >= c.funcCount()) return c.invalid(at, "unknown function");
                try c.markRef(f, c.funcCount());
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(c.funcRef(f));
                n += 1;
            },
            0x23 => {
                const g = try s.u32_();
                // WebAssembly 3.0 reads each earlier global, imported or
                // not (core 2.0 read only the imported ones).
                if (g >= nglobals) return c.invalid(at, "unknown global");
                if (c.m.globals[g].mutable) return c.invalid(at, "constant expression required");
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(c.m.globals[g].val);
                n += 1;
            },
            0xfb => {
                c.m.features.gc = true;
                const sub = try s.u32_();
                const ts = c.m.types;
                switch (sub) {
                    0, 1, 6, 7, 8 => {
                        const x = try s.u32_();
                        const nf = if (sub == 8) try s.u32_() else 0;
                        if (x >= ts.len) return c.invalid(at, "unknown type");
                        const t = &ts[x];
                        if (t.kind != (if (sub < 2) TypeKind.@"struct" else TypeKind.array)) return c.invalid(at, "type mismatch");
                        var want_list: [1]Field = undefined;
                        const fs: []const Field = switch (sub) {
                            0 => t.fields,
                            6 => blk: {
                                if (n == 0 or stack[n - 1] != @backingInt(ValType.i32)) return c.invalid(at, "type mismatch");
                                n -= 1;
                                want_list[0] = t.fields[0];
                                break :blk want_list[0..1];
                            },
                            7 => blk: {
                                if (n == 0 or stack[n - 1] != @backingInt(ValType.i32)) return c.invalid(at, "type mismatch");
                                n -= 1;
                                break :blk &.{};
                            },
                            else => &.{},
                        };
                        if (sub == 8) {
                            if (nf > n) return c.invalid(at, "type mismatch");
                            for (0..nf) |_| {
                                if (!valSub(ts, @fromBackingInt(stack[n - 1]), t.fields[0].unpacked())) return c.invalid(at, "type mismatch");
                                n -= 1;
                            }
                        }
                        var i = fs.len;
                        while (i > 0) {
                            i -= 1;
                            if (n == 0 or !valSub(ts, @fromBackingInt(stack[n - 1]), fs[i].unpacked())) return c.invalid(at, "type mismatch");
                            n -= 1;
                        }
                        if (sub == 1 or sub == 7) for (t.fields) |f| if (!f.unpacked().defaultable()) return c.invalid(at, "type mismatch");
                        stack[n] = @backingInt(ValType.ref(false, ValType.idx_bit | x));
                        n += 1;
                    },
                    26, 27, 28 => {
                        if (n == 0) return c.invalid(at, "type mismatch");
                        const v: ValType = @fromBackingInt(stack[n - 1]);
                        if (sub == 28) {
                            if (v != .i32) return c.invalid(at, "type mismatch");
                            stack[n - 1] = @backingInt(ValType.ref(false, ValType.i31_heap));
                        } else {
                            const from: u32 = if (sub == 26) ValType.extern_heap else ValType.any_heap;
                            if (!valSub(ts, v, ValType.ref(true, from))) return c.invalid(at, "type mismatch");
                            stack[n - 1] = @backingInt(ValType.ref(v.nullable(), if (sub == 26) ValType.any_heap else ValType.extern_heap));
                        }
                    },
                    else => return c.invalid(at, "constant expression required"),
                }
            },
            0x6a, 0x6b, 0x6c, 0x7c, 0x7d, 0x7e => {
                const t: ValType = if (b < 0x70) .i32 else .i64;
                if (n < 2 or stack[n - 1] != @backingInt(t) or stack[n - 2] != @backingInt(t)) return c.invalid(at, "type mismatch");
                n -= 1;
                c.m.features.extended_const = true;
            },
            else => {
                if (!isOpcode(b)) return s.fail("illegal opcode");
                return c.invalid(at, "constant expression required");
            },
        }
    }
    if (n != 1 or !valSub(c.m.types, @fromBackingInt(stack[0]), want)) return c.invalid(s.base + s.pos, "type mismatch");
    return .{ .code = s.bytes[begin..s.pos] };
}

/// Reads one constant expression of `code` for `exec.zig`. The module
/// validated it, so each read succeeds.
pub const ConstReader = struct {
    bytes: []const u8,
    pos: usize = 0,

    pub fn next(cr: *ConstReader) ?struct { op: u8, imm: u128 } {
        var diag: Diag = .{};
        var r: Reader = .{ .bytes = cr.bytes, .pos = cr.pos, .diag = &diag };
        const b = r.byte() catch return null;
        const imm: u128 = switch (b) {
            0xfd => blk: {
                _ = r.unsigned(32) catch unreachable;
                break :blk std.mem.readInt(u128, (r.take(16) catch unreachable)[0..16], .little);
            },
            0x41 => @as(u32, @bitCast(@as(i32, @intCast(r.signed(32) catch unreachable)))),
            0x42 => @as(u64, @bitCast(r.signed(64) catch unreachable)),
            0x43 => std.mem.readInt(u32, (r.take(4) catch unreachable)[0..4], .little),
            0x44 => std.mem.readInt(u64, (r.take(8) catch unreachable)[0..8], .little),
            0xd0 => blk: {
                _ = r.signed(33) catch unreachable;
                break :blk 0;
            },
            0xd2, 0x23 => r.unsigned(32) catch unreachable,
            0xfb => blk: {
                const sub = r.u32_() catch unreachable;
                var v: u128 = sub;
                switch (sub) {
                    0, 1, 6, 7 => v |= @as(u128, r.u32_() catch unreachable) << 8,
                    8 => {
                        v |= @as(u128, r.u32_() catch unreachable) << 8;
                        v |= @as(u128, r.u32_() catch unreachable) << 40;
                    },
                    else => {},
                }
                break :blk v;
            },
            else => 0,
        };
        cr.pos = r.pos;
        return .{ .op = b, .imm = imm };
    }
};
