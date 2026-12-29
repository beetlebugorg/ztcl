//! The addresses of the Raspberry Pi 5 (BCM2712) that the first image needs,
//! from the device tree of the board, and the small drivers for them: the
//! clock, the memory map, the debug UART, the mailbox, and the watchdog.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const uart = 0x10_7d00_1000;
pub const mailbox = 0x10_7c01_3880;
pub const pm = 0x10_7d20_0000;
pub const v3d = 0x10_0200_0000;

/// The ARM caches the RAM below this address, and not the RAM from it to
/// the end of the first GB: the memory that other chips read.
pub const shared = 0x2000_0000;

fn at(a: usize) *volatile u32 {
    return @ptrFromInt(a);
}
pub fn barrier() void {
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

pub fn nowUs() u64 {
    const n = asm volatile ("isb\n mrs %[n], cntpct_el0"
        : [n] "=r" (-> u64),
    );
    const hz = asm volatile ("mrs %[h], cntfrq_el0"
        : [h] "=r" (-> u64),
    );
    return n / (hz / 1_000_000);
}

/// The board starts again after US microseconds, at most 15 seconds, when
/// nobody calls this again. The firmware then starts the usual system.
pub fn watchdog(us: u32) void {
    // One tick has 1/65536 second.
    const ticks: u32 = @intCast(@min(@as(u64, us) * 65536 / 1_000_000, 0xf_ffff));
    at(pm + 0x24).* = 0x5a00_0000 | ticks;
    at(pm + 0x1c).* = 0x5a00_0000 | (at(pm + 0x1c).* & 0x00ff_ffcf) | 0x20;
}

/// The UART of the debug plug. The firmware sets its speed (BOOT_UART).
/// A UART that does not take a byte in 1 ms gets no more.
pub fn write(s: []const u8) void {
    keep(s);
    for (s) |c| {
        const t0 = nowUs();
        while (!mute and at(uart + 0x18).* & 1 << 5 != 0) if (nowUs() - t0 > 1000) {
            mute = true;
        };
        if (mute) return;
        at(uart).* = c;
    }
}
var mute = false;
/// Text for the log in memory only. The serial line takes 87 us for a letter,
/// too long for what comes many times in a second.
pub fn note(s: []const u8) void {
    keep(s);
}

/// The log also goes to 32 places of the memory. After the restart, Linux has
/// not used all of them again, and its root can read them (`/dev/vc-mem`): the
/// text "TCLOSLOG", the count of bytes, and the bytes.
pub const log = 0x2800_0000;
const log_step = 0x80_0000;
const log_size = 0x40_0000;
var log_len: usize = 0;
/// True after `mmu`.
var log_on = false;
fn keep(s: []const u8) void {
    if (!log_on) return;
    const n = @min(s.len, log_size - 16 - log_len);
    for (0..32) |i| {
        const m = log + i * log_step;
        for (s[0..n], 0..) |c, k| @as(*volatile u8, @ptrFromInt(m + 16 + log_len + k)).* = c;
        at(m + 8).* = @intCast(log_len + n);
    }
    log_len += n;
    barrier();
}

var l1: [512]u64 align(4096) = @splat(0);
var l2: [512]u64 align(4096) = @splat(0);

const uncached: u64 = 1 | 1 << 2 | 3 << 8 | 1 << 10 | 1 << 54;

/// Turns on the MMU and the caches. The first GB has pages of 2 MB, without
/// its last 4 MB, which belong to the firmware. The devices are in the GBs
/// 64 and 65.
pub fn mmu() void {
    const normal: u64 = 1 | 0 << 2 | 3 << 8 | 1 << 10;
    const device: u64 = 1 | 2 << 2 | 1 << 10 | 3 << 53;
    for (&l2, 0..) |*e, i| {
        const a = @as(u64, i) << 21;
        e.* = if (a >= 0x3fc0_0000) 0 else a | if (a < shared) normal else uncached;
    }
    l1[0] = @intFromPtr(&l2) | 3;
    l1[64] = 64 << 30 | device;
    l1[65] = 65 << 30 | device;
    // The RP1 chip behind PCIe, with the USB plugs.
    l1[112] = 112 << 30 | device;
    // Attribute 0: normal memory, write back. 1: normal with no cache. 2: device.
    const mair: u64 = 0xff | 0x44 << 8 | 0x04 << 16;
    // 39 bits of address, pages of 4 KB, 40 bits of physical address, and no
    // second table.
    const tcr: u64 = 25 | 1 << 8 | 1 << 10 | 3 << 12 | 1 << 23 | 2 << 32;
    asm volatile (
        \\dsb sy
        \\msr mair_el1, %[mair]
        \\msr tcr_el1, %[tcr]
        \\msr ttbr0_el1, %[t]
        \\isb
        \\tlbi vmalle1
        \\ic iallu
        \\dsb sy
        \\isb
        \\mrs x9, sctlr_el1
        \\mov x10, #0x1005
        \\orr x9, x9, x10
        \\msr sctlr_el1, x9
        \\isb
        :
        : [mair] "r" (mair),
          [tcr] "r" (tcr),
          [t] "r" (@intFromPtr(&l1)),
        : .{ .x9 = true, .x10 = true, .memory = true });
    for (0..32) |i| @as(*volatile [8]u8, @ptrFromInt(log + i * log_step)).* = "TCLOSLOG".*;
    log_on = true;
}

/// Sends a property call to the firmware. BUF is copied into shared memory.
pub fn property(buf: []u32) bool {
    const m: [*]volatile u32 = @ptrFromInt(shared);
    for (buf, 0..) |x, i| m[i] = x;
    barrier();
    const word: u32 = shared | 0xc000_0000 | 8;
    const t0 = nowUs();
    while (at(mailbox + 0x38).* & 1 << 31 != 0) if (nowUs() - t0 > 1_000_000) return false;
    at(mailbox + 0x20).* = word;
    while (true) {
        while (at(mailbox + 0x18).* & 1 << 30 != 0) if (nowUs() - t0 > 1_000_000) return false;
        if (at(mailbox).* == word) break;
    }
    barrier();
    for (buf, 0..) |*x, i| x.* = m[i];
    return buf[1] == 0x8000_0000;
}
pub fn clockOn(id: u32) bool {
    var b = [_]u32{ 32, 0, 0x0003_8001, 8, 0, id, 1, 0 };
    return property(&b);
}
/// The highest rate of a clock, which this also sets, or 0.
pub fn clockMax(id: u32) u32 {
    var g = [_]u32{ 32, 0, 0x0003_0004, 8, 0, id, 0, 0 };
    if (!property(&g) or g[6] == 0) return 0;
    var s = [_]u32{ 36, 0, 0x0003_8002, 12, 0, id, g[6], 0, 0 };
    return if (property(&s)) s[6] else 0;
}

pub const Screen = struct { base: usize, width: u32, height: u32, pitch: u32, depth: u32 };
/// The picture that the firmware sends to HDMI, with blue in the low bits.
/// The firmware made it at the start, and its size and depth stay: with 32
/// bits asked here, it says yes and shows the old one. `framebuffer_depth` of
/// the settings changes it.
pub fn screen() ?Screen {
    var b = [_]u32{ 25 * 4, 0, 0x0004_0003, 8, 0, 0, 0, 0x0004_0005, 4, 0, 0, 0x0004_0008, 4, 0, 0, 0x0004_0001, 8, 0, 4096, 0, 0, 0, 0, 0, 0 };
    b[0] = 22 * 4;
    if (!property(b[0..22])) return null;
    const s: Screen = .{ .base = b[18] & 0x3fff_ffff, .width = b[5], .height = b[6], .pitch = b[14], .depth = b[10] };
    if (s.base == 0 or s.width == 0 or s.height == 0 or (s.depth != 16 and s.depth != 32)) return null;
    // It can lie in the last 4 MB, which `mmu` leaves out.
    var a = s.base & ~@as(usize, 0x1f_ffff);
    while (a < s.base + s.pitch * s.height) : (a += 0x20_0000) l2[a >> 21] = a | uncached;
    asm volatile (
        \\dsb sy
        \\tlbi vmalle1
        \\dsb sy
        \\isb
        ::: .{ .memory = true });
    return s;
}
