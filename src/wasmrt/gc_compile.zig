//! The validation of the GC instructions of WebAssembly 3.0, the
//! opcodes after 0xFB: struct and array instructions, ref.test,
//! ref.cast, br_on_cast, the conversions between any and extern, and
//! i31. Each one checks its operands on the stack of `Compiler` and
//! writes one instruction for `gc.zig`; br_on_cast writes a test and a
//! br_if after it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const Compiler = mod.Compiler;
const DecodeError = mod.DecodeError;
const ValType = mod.ValType;
const FuncType = mod.FuncType;
const TypeKind = mod.TypeKind;
const heapTop = mod.heapTop;
const op = mod.op;
const I = ValType.i32;

/// The type `x` of the module, which must be of kind `kind`.
fn gcType(k: *Compiler, x: u32, kind: TypeKind) DecodeError!*const FuncType {
    const ts = k.c.m.types;
    if (x >= ts.len) return k.err("unknown type");
    if (ts[x].kind != kind) return k.err("type mismatch");
    return &ts[x];
}

fn refOf(x: u32) ValType {
    return ValType.ref(true, ValType.idx_bit | x);
}

/// The GC instructions after 0xFB (WebAssembly 3.0).
pub fn compileFb(k: *Compiler) DecodeError!void {
    const r = k.r;
    const c = k.c;
    const sub = try r.u32_();
    if (sub > 30) return r.fail("illegal opcode");
    const code: u16 = @intCast(op.fb + sub);
    c.m.features.gc = true;
    switch (sub) {
        0, 1 => {
            const x = try r.u32_();
            const t = try gcType(k, x, .@"struct");
            if (sub == 0) {
                var i = t.fields.len;
                while (i > 0) {
                    i -= 1;
                    try k.pop(t.fields[i].unpacked());
                }
            } else for (t.fields) |f| if (!f.unpacked().defaultable()) return k.err("type mismatch");
            try k.pushT(ValType.ref(false, ValType.idx_bit | x));
            try k.emit(.{ .op = code, .a = x });
        },
        2, 3, 4, 5 => {
            const x = try r.u32_();
            const y = try r.u32_();
            const t = try gcType(k, x, .@"struct");
            if (y >= t.fields.len) return k.err("unknown field");
            const f = t.fields[y];
            if (sub == 5) {
                if (!f.mutable) return k.err("immutable field");
                try k.pop(f.unpacked());
                try k.pop(refOf(x));
            } else {
                if ((sub == 2) != (f.pack == 0)) return k.err("type mismatch");
                try k.pop(refOf(x));
                try k.pushT(f.unpacked());
            }
            const slot = @import("gc.zig").fieldSlot(t, y);
            try k.emit(.{ .op = code, .a = x, .b = (@as(u64, y) << 32) | slot });
        },
        6, 7 => {
            const x = try r.u32_();
            const t = try gcType(k, x, .array);
            try k.pop(I);
            if (sub == 6) try k.pop(t.fields[0].unpacked()) else if (!t.fields[0].unpacked().defaultable()) return k.err("type mismatch");
            try k.pushT(ValType.ref(false, ValType.idx_bit | x));
            try k.emit(.{ .op = code, .a = x });
        },
        8 => {
            const x = try r.u32_();
            const n = try r.u32_();
            const t = try gcType(k, x, .array);
            if (n > 10_000) return k.err("type mismatch");
            for (0..n) |_| try k.pop(t.fields[0].unpacked());
            try k.pushT(ValType.ref(false, ValType.idx_bit | x));
            try k.emit(.{ .op = code, .a = x, .b = n });
        },
        9, 10, 18, 19 => {
            const x = try r.u32_();
            const seg = try r.u32_();
            const t = try gcType(k, x, .array);
            const f = t.fields[0];
            if (sub == 9 or sub == 18) {
                if (f.pack == 0 and f.val.isRef()) return k.err("array type is not numeric or vector");
                const dc = c.data_count orelse return r.fail("data count section required");
                if (seg >= dc) return k.err("unknown data segment");
            } else {
                if (seg >= c.m.elems.len) return k.err("unknown elem segment");
                if (f.pack != 0 or !k.sub(c.m.elems[seg].type, f.val)) return k.err("type mismatch");
            }
            if (sub >= 18) {
                if (!f.mutable) return k.err("immutable array");
                try k.pop(I);
                try k.pop(I);
                try k.pop(I);
                try k.pop(refOf(x));
                try k.emit(.{ .op = code, .a = x, .b = @as(u64, seg) << 32 });
            } else {
                try k.pop(I);
                try k.pop(I);
                try k.pushT(ValType.ref(false, ValType.idx_bit | x));
                try k.emit(.{ .op = code, .a = x, .b = seg });
            }
        },
        11, 12, 13, 14 => {
            const x = try r.u32_();
            const t = try gcType(k, x, .array);
            const f = t.fields[0];
            if (sub == 14) {
                if (!f.mutable) return k.err("immutable array");
                try k.pop(f.unpacked());
                try k.pop(I);
                try k.pop(refOf(x));
            } else {
                if ((sub == 11) != (f.pack == 0)) return k.err("type mismatch");
                try k.pop(I);
                try k.pop(refOf(x));
                try k.pushT(f.unpacked());
            }
            try k.emit(.{ .op = code, .a = x });
        },
        15 => {
            try k.pop(ValType.ref(true, ValType.array_heap));
            try k.pushT(I);
            try k.emit(.{ .op = code });
        },
        16 => {
            const x = try r.u32_();
            const t = try gcType(k, x, .array);
            if (!t.fields[0].mutable) return k.err("immutable array");
            try k.pop(I);
            try k.pop(t.fields[0].unpacked());
            try k.pop(I);
            try k.pop(refOf(x));
            try k.emit(.{ .op = code, .a = x });
        },
        17 => {
            const x = try r.u32_();
            const y = try r.u32_();
            const td = try gcType(k, x, .array);
            const ts = try gcType(k, y, .array);
            if (!td.fields[0].mutable) return k.err("immutable array");
            const fd = td.fields[0];
            const fs = ts.fields[0];
            if (fd.pack != fs.pack or (fd.pack == 0 and !k.sub(fs.val, fd.val))) return k.err("array types do not match");
            try k.pop(I);
            try k.pop(I);
            try k.pop(refOf(y));
            try k.pop(I);
            try k.pop(refOf(x));
            try k.emit(.{ .op = code, .a = x, .b = y });
        },
        20, 21, 22, 23 => {
            const h = try r.heapType();
            // No test or cast takes a continuation.
            if (heapTop(c.m.types, h) == ValType.cont_heap) return k.err("invalid cast");
            const nul = sub & 1 != 0;
            const t = try k.popRef();
            if (t) |v| if (v.heap() != ValType.bot_heap and heapTop(c.m.types, v.heap()) != heapTop(c.m.types, h)) return k.err("type mismatch");
            if (sub < 22) try k.pushT(I) else try k.pushT(ValType.ref(nul, h));
            try k.emit(.{ .op = if (sub < 22) op.fb + 20 else op.fb + 22, .a = h, .b = @intFromBool(nul) });
        },
        24, 25 => {
            const flags = try r.byte();
            if (flags > 3) return r.fail("malformed br_on_cast flags");
            const d = try r.u32_();
            const h1 = try r.heapType();
            const h2 = try r.heapType();
            if (heapTop(c.m.types, h1) == ValType.cont_heap or heapTop(c.m.types, h2) == ValType.cont_heap) return k.err("invalid cast");
            const rt1 = ValType.ref(flags & 1 != 0, h1);
            const rt2 = ValType.ref(flags & 2 != 0, h2);
            if (!k.sub(rt2, rt1)) return k.err("type mismatch");
            // The type that fails the cast: rt1 without null when rt2 takes null.
            const diff = ValType.ref(rt1.nullable() and !rt2.nullable(), h1);
            const lt = (try k.label(d)).labelTypes();
            if (lt.len == 0) return k.err("type mismatch");
            const taken = if (sub == 24) rt2 else diff;
            if (!k.sub(taken, lt[lt.len - 1])) return k.err("type mismatch");
            try k.pop(rt1);
            try k.pops(lt[0 .. lt.len - 1]);
            try k.pushes(lt[0 .. lt.len - 1]);
            try k.emit(.{ .op = code, .a = h2, .b = @intFromBool(rt2.nullable()) });
            const at = k.pc();
            const tg = try k.branchTo(d, at, false);
            try k.emit(.{ .op = op.br_if, .a = tg.pc, .b = (@as(u64, tg.arity) << 32) | tg.height });
            try k.pushT(if (sub == 24) diff else rt2);
        },
        26, 27 => {
            const from: u32 = if (sub == 26) ValType.extern_heap else ValType.any_heap;
            const to: u32 = if (sub == 26) ValType.any_heap else ValType.extern_heap;
            const t = try k.popRef();
            var nul = false;
            if (t) |v| {
                if (!k.sub(v, ValType.ref(true, from))) return k.err("type mismatch");
                nul = v.nullable();
            }
            try k.pushT(ValType.ref(nul, to));
            try k.emit(.{ .op = code });
        },
        28 => {
            try k.pop(I);
            try k.pushT(ValType.ref(false, ValType.i31_heap));
            try k.emit(.{ .op = code });
        },
        29, 30 => {
            try k.pop(ValType.ref(true, ValType.i31_heap));
            try k.pushT(I);
            try k.emit(.{ .op = code });
        },
        else => return r.fail("illegal opcode"),
    }
}
