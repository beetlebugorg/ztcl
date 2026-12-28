//! Random bytes for the keys of TLS: the hardware source of the BCM2712,
//! through a ChaCha20 generator, as `pi/rng.zig` does for the Zero.
//!
//! The firmware leaves the source on. The low byte of the register at 0x24 is
//! the count of words that wait, and 0x20 gives one: facts from the driver
//! rng200 of NetBSD (two-clause BSD).
//!
//! With no word from the source there are no bytes: `init` fails, and the board
//! then has no network, because a key from the time is no key.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");

const regs = 0x10_7d20_8000;
var gen: std.Random.ChaCha = undefined;
var on = false;
var since_seed: usize = 0;

fn at(a: usize) *volatile u32 {
    return @ptrFromInt(a);
}

fn hardware(out: []u8) bool {
    var i: usize = 0;
    var last: u32 = 0;
    while (i < out.len) : (i += 4) {
        const t0 = board.nowUs();
        while (at(regs + 0x24).* & 0xff == 0) if (board.nowUs() - t0 > 50_000) return false;
        const w = at(regs + 0x20).*;
        // A source that is stuck gives the same word again.
        if (w == last) return false;
        last = w;
        const n = @min(4, out.len - i);
        @memcpy(out[i..][0..n], std.mem.asBytes(&w)[0..n]);
    }
    return true;
}

pub fn init() error{NoRandom}!void {
    var seed: [std.Random.ChaCha.secret_seed_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &seed);
    if (!hardware(&seed)) return error.NoRandom;
    gen = .init(seed);
    on = true;
}

pub fn fill(out: []u8) void {
    if (!on) @panic("no random source");
    if (since_seed >= 1 << 20) {
        var more: [32]u8 = undefined;
        if (hardware(&more)) {
            gen.addEntropy(&more);
            since_seed = 0;
        }
        std.crypto.secureZero(u8, &more);
    }
    gen.fill(out);
    since_seed += out.len;
}
