//! The CPU of the speech kernels, read at run time: which of the loops of
//! `matmul.zig` it can run.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const Isa = @import("speech_matmul").Isa;

pub fn has(isa: Isa) bool {
    if (isa == .plain) return true;
    return switch (builtin.cpu.arch) {
        .x86_64 => x86(isa),
        .aarch64 => isa == .dotprod and dotprod(),
        else => false,
    };
}

const Regs = struct { a: u32, b: u32, c: u32, d: u32 };

fn cpuid(leaf: u32, sub: u32) Regs {
    var a: u32 = undefined;
    var b: u32 = undefined;
    var c: u32 = undefined;
    var d: u32 = undefined;
    asm volatile ("cpuid"
        : [a] "={eax}" (a),
          [b] "={ebx}" (b),
          [c] "={ecx}" (c),
          [d] "={edx}" (d),
        : [leaf] "{eax}" (leaf),
          [sub] "{ecx}" (sub),
    );
    return .{ .a = a, .b = b, .c = c, .d = d };
}

fn bit(v: u32, n: u5) bool {
    return v >> n & 1 == 1;
}

/// Each form has all the features that build.zig gives its module
/// (`speechModule`).
fn x86(isa: Isa) bool {
    if (comptime builtin.cpu.arch != .x86_64) return false;
    if (cpuid(0, 0).a < 7) return false;
    const l1 = cpuid(1, 0);
    // SSE3, SSSE3, FMA, SSE4.1, SSE4.2, POPCNT, OSXSAVE, AVX, F16C.
    for ([_]u5{ 0, 9, 12, 19, 20, 23, 27, 28, 29 }) |n| if (!bit(l1.c, n)) return false;
    const state = asm volatile ("xgetbv"
        : [lo] "={eax}" (-> u32),
        : [n] "{ecx}" (@as(u32, 0)),
        : .{ .edx = true });
    if (state & 6 != 6) return false;
    const l7 = cpuid(7, 0);
    // AVX2, BMI, BMI2.
    if (!bit(l7.b, 5) or !bit(l7.b, 3) or !bit(l7.b, 8)) return false;
    return switch (isa) {
        .avx2 => true,
        .avxvnni => l7.a >= 1 and bit(cpuid(7, 1).a, 4),
        // The ZMM state is on; F, DQ, BW, VL, and VNNI.
        .vnni => state & 0xe6 == 0xe6 and bit(l7.b, 16) and bit(l7.b, 17) and bit(l7.b, 30) and bit(l7.b, 31) and bit(l7.c, 11),
        else => false,
    };
}

extern "kernel32" fn IsProcessorFeaturePresent(feature: u32) callconv(.winapi) i32;

fn dotprod() bool {
    if (comptime builtin.cpu.arch != .aarch64) return false;
    if (comptime builtin.cpu.has(.aarch64, .dotprod)) return true;
    return switch (builtin.os.tag) {
        // AT_HWCAP, ASIMDDP.
        .linux => std.os.linux.getauxval(16) >> 20 & 1 == 1,
        // PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE.
        .windows => IsProcessorFeaturePresent(43) != 0,
        // macOS: the target of Zig has it (the M1).
        else => false,
    };
}
