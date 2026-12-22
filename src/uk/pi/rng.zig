//! Random bytes for the keys of TLS: the hardware RNG of the BCM2710,
//! through a ChaCha20 generator.
//!
//! The RNG of the board (at 0x104000 of the peripherals) gives a 32-bit
//! word at a time, and slowly. It seeds the generator with 32 bytes at
//! the start, and again with 32 bytes after each 1 MB of output, mixed
//! with the time. The generator (`std.Random.ChaCha`) gives the bytes:
//! fast, and with forward secrecy, as it rekeys after each call.
//!
//! The RNG warms up first: the first 0x40000 values are thrown away, as
//! the FreeBSD driver does (sys/arm/broadcom/bcm2835/bcm2835_rng.c,
//! two-clause BSD: BCM2835_RND_VAL_WARM_CNT = 0x40000, written to the
//! status register at 0x04).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");
const bus = @import("../bus.zig");

const regs: bus.Bus = .{ .base = board.peri_base + 0x10_4000 };
const CTRL = 0x0;
const STATUS = 0x4;
const DATA = 0x8;
const warmup: u32 = 0x40000;

var on = false;
var gen: std.Random.ChaCha = undefined;
var since_seed: usize = 0;
/// True while the state of `gen` comes from the time and not from the RNG.
var weak = true;
var mutex: std.atomic.Mutex = .unlocked;

/// Starts the RNG. The emulator has none: the seed is then the time.
pub fn init() void {
    regs.write(STATUS, warmup);
    regs.write(CTRL, 1);
    on = true;
    var seed: [std.Random.ChaCha.secret_seed_length]u8 = undefined;
    weak = !hardware(&seed);
    gen = .init(seed);
    std.crypto.secureZero(u8, &seed);
}

/// One word of the RNG, or null when the RNG gives none within a limit
/// (an emulator with no RNG).
fn word() ?u32 {
    const t0 = bus.nowUs();
    while (regs.read(STATUS) >> 24 == 0) {
        if (bus.nowUs() - t0 > 10_000) return null;
    }
    return regs.read(DATA);
}

/// Fills OUT from the RNG. False when a word is of the time in place of
/// the RNG.
fn hardware(out: []u8) bool {
    var ok = true;
    var i: usize = 0;
    while (i < out.len) : (i += 4) {
        const w = word() orelse t: {
            ok = false;
            break :t @as(u32, @truncate(@as(u64, @bitCast(bus.nowUs())) *% 0x9e37_79b9_7f4a_7c15 >> 32));
        };
        const n = @min(4, out.len - i);
        @memcpy(out[i..][0..n], std.mem.asBytes(&w)[0..n]);
    }
    return ok;
}

/// Fills OUT with random bytes. Any core can call it. With no RNG the
/// bytes come from the time.
pub fn fill(out: []u8) void {
    while (!mutex.tryLock()) std.atomic.spinLoopHint();
    defer mutex.unlock();
    if (!on) init();
    reseed(since_seed >= 1 << 20);
    gen.fill(out);
    since_seed += out.len;
}

/// Mixes new bytes of the RNG into the state when `due`.
fn reseed(due: bool) void {
    if (!due) return;
    var more: [32 + 8]u8 = undefined;
    if (hardware(more[0..32])) weak = false;
    std.mem.writeInt(i64, more[32..40], bus.nowUs(), .little);
    gen.addEntropy(&more);
    std.crypto.secureZero(u8, &more);
    since_seed = 0;
}

/// The `fill` of `Interp.hosts.random` for TclOS, which gives the bytes
/// of `ztcl::crypto random`: `.{ .fill = rng.hostFill }`. False on a
/// board whose RNG gives no word, so that the command is an error.
pub fn hostFill(_: ?*anyopaque, buf: []u8) bool {
    while (!mutex.tryLock()) std.atomic.spinLoopHint();
    defer mutex.unlock();
    if (!on) init();
    reseed(weak or since_seed >= 1 << 20);
    if (weak) return false;
    gen.fill(buf);
    since_seed += buf.len;
    return true;
}
