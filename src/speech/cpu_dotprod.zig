//! The loops of `matmul.zig` for a CPU with the dot product of arm64. build.zig
//! compiles this file as its own module with these features, and
//! `kernels.zig` calls it only on a CPU that has them. The functions take
//! pointers and slices only, so the ABI is the one of each other module.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const m = @import("speech_matmul");

pub fn linear(j: *const m.Job, lo: usize, hi: usize) void {
    m.part(.dotprod, j, lo, hi);
}

pub fn quantRow(q: [*]i8, x: []const f32) f32 {
    return m.quantRow(q, x);
}

pub fn gate(g: m.Gate, a: []f32, b: [*]const f32) void {
    m.gate(g, a, b);
}

pub fn attn(a: *const m.Attn, p: usize) void {
    m.attn(.dotprod, a, p);
}

pub fn tap(out: []f32, a: [*]const f32, w: [*]const f32) void {
    m.tap(.dotprod, out, a, w);
}
