//! The NES around the 6502 of sim.zig: the PPU, the controllers, the
//! writes to the APU, and a mapper, as much as the tests of a compiled
//! program need. The rules come from the prose pages of the NESdev wiki
//! (PPU registers, PPU scrolling, PPU rendering, PPU sprite evaluation,
//! OAM DMA, the standard controller, NTSC video, CNROM).
//!
//! Time: the PPU makes 3 dots for each cycle of the CPU. A frame has 262
//! lines of 341 dots; with rendering on, the pre-render line of each odd
//! frame is one dot shorter, so a frame is 29,780.5 cycles of the CPU.
//! The PPU catches up with the CPU before each access to a register and
//! after each instruction, one event at a time:
//!
//! - Dot 256 of each visible line (0 to 239): the line is drawn with the
//!   registers of that moment, then the vertical part of `v` goes down a
//!   line and the horizontal part comes from `t`.
//! - Dot 1 of line 241: the vblank flag, the NMI when bit 7 of $2000 is
//!   on, and the end of a frame.
//! - Dot 1 of line 261: the vblank flag, the hit of sprite 0, and the
//!   overflow go off. At dot 256 the horizontal part of `v` comes from
//!   `t`, and at dot 304 the vertical part.
//!
//! So a write in the middle of a line shows from the next line, and the
//! hit of sprite 0 shows at the end of its line. A line draws the
//! background from `v` and the fine x, and the first 8 sprites of OAM
//! that cover the line, at the Y of OAM plus 1, in 8x8 or 8x16. The
//! simulator keeps the 6-bit color of each pixel; `png` turns a frame
//! into RGB with a palette that it computes from the levels of the NTSC
//! signal of the 2C02.
//!
//! The counts for the budget of a frame: the cycles from the start of a
//! vblank to the last access to the PPU in that vblank, the cycles from
//! the vblank before a write of 1 to the mark port ($401D) to a write of
//! 0, the vblanks between the two (late frames), and each
//! access to $2004, $2006, or $2007 while the PPU draws.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const ApuWrite = struct { cycle: u64, reg: u8, value: u8 };

pub const dots_line = 341;
pub const lines = 262;

pub const Nes = struct {
    gpa: std.mem.Allocator,
    chr: []const u8,
    /// The CHR RAM of a UxROM cartridge, which `chr` shows, and its PRG
    /// ROM in the order of the banks.
    chr_ram: []u8 = &.{},
    prg: []const u8 = &.{},
    mapper: u8 = 0,
    bank: u8 = 0,
    vram: [2048]u8 = @as([2048]u8, @splat(0)),
    pal: [32]u8 = @as([32]u8, @splat(0)),
    oam: [256]u8 = @as([256]u8, @splat(0xff)),
    ctrl: u8 = 0,
    mask: u8 = 0,
    status: u8 = 0,
    oam_addr: u8 = 0,
    v: u16 = 0,
    t: u16 = 0,
    fx: u8 = 0,
    w: bool = false,
    rbuf: u8 = 0,
    /// The place of the PPU: the line, the dot of the next event, and
    /// the absolute dot of the start of the line.
    line: u32 = 0,
    line_start: u64 = 0,
    ev: u8 = 0,
    odd: bool = false,
    /// The frames that ended: the count of vblanks.
    frames: u64 = 0,
    nmi: bool = false,
    fb: [240 * 256]u8 = @as([240 * 256]u8, @splat(0)),
    /// The input: the byte of the pad in each frame, the last one holds.
    pads: []const u8 = &.{},
    strobe: bool = false,
    shift: [2]u8 = .{ 0, 0 },
    apu: ?*std.ArrayList(ApuWrite) = null,
    /// The frames to keep as PNG, and the PNG files.
    shots: []const u64 = &.{},
    pngs: std.ArrayList(struct { frame: u64, png: []u8 }) = .empty,
    /// The counts of the budget.
    vblank_at: u64 = 0,
    in_vblank: bool = false,
    vblank_max: u64 = 0,
    work_max: u64 = 0,
    works: u64 = 0,
    late: u64 = 0,
    bad: u64 = 0,
    /// The vblank of the start of the work of a frame, while it runs.
    work_from: ?u64 = null,

    pub fn deinit(n: *Nes) void {
        for (n.pngs.items) |p| n.gpa.free(p.png);
        n.pngs.deinit(n.gpa);
        if (n.chr_ram.len > 0) n.gpa.free(n.chr_ram);
    }

    fn rendering(n: *const Nes) bool {
        return n.mask & 0x18 != 0;
    }

    /// The dot of the PPU at a cycle of the CPU.
    fn dotOf(cycles: u64) u64 {
        return cycles * 3;
    }

    /// The dots of the current line.
    fn lineLen(n: *const Nes) u64 {
        return if (n.line == 261 and n.odd and n.rendering()) dots_line - 1 else dots_line;
    }

    /// The dots of the events of a line, in order.
    fn events(line: u32) []const u16 {
        if (line < 240) return &.{256};
        if (line == 241) return &.{1};
        if (line == 261) return &.{ 1, 256, 304 };
        return &.{};
    }

    /// Runs the PPU to the cycle of the CPU.
    pub fn catchUp(n: *Nes, cycles: u64) void {
        const target = dotOf(cycles);
        while (true) {
            const evs = events(n.line);
            if (n.ev < evs.len) {
                const at = n.line_start + evs[n.ev];
                if (at > target) return;
                n.event(evs[n.ev], cycles);
                n.ev += 1;
                continue;
            }
            const next = n.line_start + n.lineLen();
            if (next > target) return;
            n.line_start = next;
            n.ev = 0;
            n.line += 1;
            if (n.line == lines) {
                n.line = 0;
                n.odd = !n.odd;
            }
        }
    }

    fn event(n: *Nes, dot: u16, cycles: u64) void {
        if (n.line < 240) {
            n.drawLine(n.line);
            if (n.rendering()) {
                n.incY();
                n.v = (n.v & ~@as(u16, 0x041f)) | (n.t & 0x041f);
            }
            return;
        }
        if (n.line == 241) {
            n.status |= 0x80;
            if (n.ctrl & 0x80 != 0) n.nmi = true;
            n.frameEnd();
            n.vblank_at = (n.line_start + 1) / 3;
            n.in_vblank = true;
            _ = cycles;
            return;
        }
        // Line 261.
        switch (dot) {
            1 => {
                n.status &= 0x1f;
                n.in_vblank = false;
            },
            256 => if (n.rendering()) {
                n.v = (n.v & ~@as(u16, 0x041f)) | (n.t & 0x041f);
            },
            else => if (n.rendering()) {
                n.v = (n.v & ~@as(u16, 0x7be0)) | (n.t & 0x7be0);
            },
        }
    }

    fn frameEnd(n: *Nes) void {
        for (n.shots) |f| if (f == n.frames) {
            const png = toPng(n.gpa, &n.fb) catch return;
            n.pngs.append(n.gpa, .{ .frame = f, .png = png }) catch n.gpa.free(png);
        };
        n.frames += 1;
        if (n.work_from != null) n.late += 1;
    }

    /// A write of the mark port: 1 starts the work of a frame, 0 ends it.
    /// The work counts from the start of the vblank before its start, so
    /// it has the handler of the NMI too. A vblank in the work is a late
    /// frame.
    pub fn mark(n: *Nes, v: u8, cycles: u64) void {
        n.catchUp(cycles);
        if (v != 0) {
            n.work_from = n.vblank_at;
            return;
        }
        const from = n.work_from orelse return;
        n.work_max = @max(n.work_max, cycles -| from);
        n.works += 1;
        n.work_from = null;
    }

    fn incY(n: *Nes) void {
        if (n.v & 0x7000 != 0x7000) {
            n.v += 0x1000;
            return;
        }
        n.v &= ~@as(u16, 0x7000);
        var y = (n.v & 0x03e0) >> 5;
        if (y == 29) {
            y = 0;
            n.v ^= 0x0800;
        } else if (y == 31) {
            y = 0;
        } else y += 1;
        n.v = (n.v & ~@as(u16, 0x03e0)) | (y << 5);
    }

    /// The byte of the CHR ROM at a PPU address below $2000.
    fn chrAt(n: *const Nes, a: u16) u8 {
        const off = @as(usize, n.bank) * 0x2000 + (a & 0x1fff);
        return if (off < n.chr.len) n.chr[off] else 0;
    }

    /// The index in the 2 KB of a nametable address: vertical mirroring.
    fn ntIndex(a: u16) usize {
        return a & 0x07ff;
    }

    fn palIndex(a: u16) usize {
        var i = a & 0x1f;
        if (i & 0x13 == 0x10) i &= 0x0f;
        return i;
    }

    fn ppuRead(n: *const Nes, a0: u16) u8 {
        const a = a0 & 0x3fff;
        if (a < 0x2000) return n.chrAt(a);
        if (a < 0x3f00) return n.vram[ntIndex(a)];
        return n.pal[palIndex(a)];
    }

    fn ppuWrite(n: *Nes, a0: u16, b: u8) void {
        const a = a0 & 0x3fff;
        if (a < 0x2000) {
            if (n.chr_ram.len > 0) n.chr_ram[a] = b;
            return;
        }
        if (a < 0x3f00) {
            n.vram[ntIndex(a)] = b;
            return;
        }
        n.pal[palIndex(a)] = b & 0x3f;
    }

    fn drawing(n: *const Nes) bool {
        return n.rendering() and (n.line < 240 or n.line == 261);
    }

    /// An access to the PPU for the counts of the budget.
    fn touch(n: *Nes, cycles: u64, data: bool) void {
        // A write with the picture off has no time limit.
        if (n.in_vblank and n.rendering()) n.vblank_max = @max(n.vblank_max, cycles -| n.vblank_at);
        if (data and n.drawing()) n.bad += 1;
    }

    pub fn read(n: *Nes, addr: u16, cycles: u64) u8 {
        n.catchUp(cycles);
        if (addr < 0x4000) switch (addr & 7) {
            2 => {
                const s = n.status;
                n.status &= 0x7f;
                n.w = false;
                return s;
            },
            4 => return n.oam[n.oam_addr],
            7 => {
                n.touch(cycles, true);
                const a = n.v & 0x3fff;
                var r = n.rbuf;
                n.rbuf = n.ppuRead(a);
                if (a >= 0x3f00) {
                    r = n.pal[palIndex(a)];
                    n.rbuf = n.vram[ntIndex(a)];
                }
                n.v +%= if (n.ctrl & 4 != 0) 32 else 1;
                return r;
            },
            else => return 0,
        };
        if (addr == 0x4016 or addr == 0x4017) {
            const i = addr - 0x4016;
            const bit = n.shift[i] & 1;
            if (!n.strobe) n.shift[i] = (n.shift[i] >> 1) | 0x80;
            return 0x40 | bit;
        }
        return 0;
    }

    /// The pad of the current frame.
    fn padNow(n: *const Nes) u8 {
        if (n.pads.len == 0) return 0;
        return n.pads[@min(n.frames, n.pads.len - 1)];
    }

    /// A write to a register. Gives the extra cycles of the CPU: 513 or
    /// 514 for an OAM DMA.
    pub fn write(n: *Nes, addr: u16, b: u8, cycles: u64, ram: *const [0x10000]u8) u64 {
        n.catchUp(cycles);
        if (addr < 0x4000) {
            n.touch(cycles, addr & 7 == 4 or addr & 7 == 7);
            switch (addr & 7) {
                0 => {
                    const was = n.ctrl;
                    n.ctrl = b;
                    n.t = (n.t & ~@as(u16, 0x0c00)) | (@as(u16, b & 3) << 10);
                    if (was & 0x80 == 0 and b & 0x80 != 0 and n.status & 0x80 != 0) n.nmi = true;
                },
                1 => n.mask = b,
                3 => n.oam_addr = b,
                4 => {
                    n.oam[n.oam_addr] = b;
                    n.oam_addr +%= 1;
                },
                5 => {
                    if (!n.w) {
                        n.t = (n.t & ~@as(u16, 0x001f)) | (b >> 3);
                        n.fx = b & 7;
                    } else {
                        n.t = (n.t & 0x0c1f) | (@as(u16, b & 7) << 12) | (@as(u16, b & 0xf8) << 2);
                    }
                    n.w = !n.w;
                },
                6 => {
                    if (!n.w) {
                        n.t = (n.t & 0x00ff) | (@as(u16, b & 0x3f) << 8);
                    } else {
                        n.t = (n.t & 0xff00) | b;
                        n.v = n.t;
                    }
                    n.w = !n.w;
                },
                7 => {
                    n.ppuWrite(n.v, b);
                    n.v +%= if (n.ctrl & 4 != 0) 32 else 1;
                },
                else => {},
            }
            return 0;
        }
        if (addr == 0x4014) {
            n.touch(cycles, false);
            const page = @as(usize, b) << 8;
            for (0..256) |i| n.oam[(n.oam_addr +% @as(u8, @intCast(i)))] = ram[page + i];
            return 513 + (cycles & 1);
        }
        if (addr == 0x4016) {
            const s = b & 1 != 0;
            if (s or n.strobe) {
                // The first read gives A, bit 7 of the byte of the pad.
                n.shift = .{ @bitReverse(n.padNow()), 0 };
            }
            n.strobe = s;
            return 0;
        }
        if (addr <= 0x4017) {
            if (n.apu) |l| l.append(n.gpa, .{ .cycle = cycles, .reg = @intCast(addr - 0x4000), .value = b }) catch {};
        }
        return 0;
    }

    /// A write to the ROM: the mapper.
    /// A write to the ROM. A bus conflict ANDs the byte with the byte of
    /// the ROM. CNROM selects a bank of CHR ROM. UxROM selects the bank
    /// of PRG ROM at $8000: the result is the 16 KB to put there.
    pub fn romWrite(n: *Nes, b: u8, rom: u8) ?[]const u8 {
        if (n.mapper == 3) n.bank = (b & rom) & 3;
        if (n.mapper == 2 and n.prg.len >= 0x8000) {
            const banks = n.prg.len / 0x4000;
            const k = @as(usize, b & rom) % banks;
            return n.prg[k * 0x4000 ..][0..0x4000];
        }
        return null;
    }

    // ---- The drawing of a line ----

    fn drawLine(n: *Nes, y: u32) void {
        const row = n.fb[y * 256 ..][0..256];
        if (!n.rendering()) {
            @memset(row, n.pal[0]);
            return;
        }
        // The background: the color index of each pixel, 0 for none.
        var bg: [256]u8 = @as([256]u8, @splat(0));
        if (n.mask & 0x08 != 0) {
            var v = n.v;
            var fx: u16 = n.fx;
            const fine_y = (v >> 12) & 7;
            const base: u16 = if (n.ctrl & 0x10 != 0) 0x1000 else 0;
            var x: usize = 0;
            while (x < 256) {
                const nt = 0x2000 | (v & 0x0fff);
                const tile = n.ppuRead(nt);
                const at = n.ppuRead(0x23c0 | (v & 0x0c00) | ((v >> 4) & 0x38) | ((v >> 2) & 0x07));
                const sh: u3 = @intCast(((v >> 4) & 4) | (v & 2));
                const pal = (at >> sh) & 3;
                const lo = n.ppuRead(base + @as(u16, tile) * 16 + fine_y);
                const hi = n.ppuRead(base + @as(u16, tile) * 16 + fine_y + 8);
                while (fx < 8 and x < 256) : (fx += 1) {
                    const b: u3 = @intCast(7 - fx);
                    const p = ((lo >> b) & 1) | (((hi >> b) & 1) << 1);
                    bg[x] = if (p == 0) 0 else pal * 4 + p;
                    x += 1;
                }
                fx = 0;
                // The next tile: coarse x, and the nametable at 31.
                if (v & 0x1f == 31) {
                    v &= ~@as(u16, 0x1f);
                    v ^= 0x0400;
                } else v += 1;
            }
            if (n.mask & 0x02 == 0) @memset(bg[0..8], 0);
        }
        // The sprites: the first 8 that cover the line.
        var sp: [256]u8 = @as([256]u8, @splat(0));
        var behind: [256]bool = @as([256]bool, @splat(false));
        var zero: [256]bool = @as([256]bool, @splat(false));
        if (n.mask & 0x10 != 0) {
            const h: u32 = if (n.ctrl & 0x20 != 0) 16 else 8;
            var count: u32 = 0;
            for (0..64) |i| {
                const sy = @as(u32, n.oam[i * 4]) + 1;
                if (y < sy or y >= sy + h) continue;
                count += 1;
                if (count > 8) {
                    n.status |= 0x20;
                    break;
                }
                const tile = n.oam[i * 4 + 1];
                const attr = n.oam[i * 4 + 2];
                const sx = n.oam[i * 4 + 3];
                var r: u32 = y - sy;
                if (attr & 0x80 != 0) r = h - 1 - r;
                var addr: u16 = undefined;
                if (h == 16) {
                    const t: u16 = (tile & 0xfe) + @as(u16, if (r >= 8) 1 else 0);
                    addr = (@as(u16, tile & 1) << 12) + t * 16 + @as(u16, @intCast(r & 7));
                } else {
                    const base: u16 = if (n.ctrl & 0x08 != 0) 0x1000 else 0;
                    addr = base + @as(u16, tile) * 16 + @as(u16, @intCast(r));
                }
                const lo = n.ppuRead(addr);
                const hi = n.ppuRead(addr + 8);
                for (0..8) |c| {
                    const px = @as(usize, sx) + c;
                    if (px > 255) break;
                    const b: u3 = @intCast(if (attr & 0x40 != 0) c else 7 - c);
                    const p = ((lo >> b) & 1) | (((hi >> b) & 1) << 1);
                    if (p == 0 or sp[px] != 0) continue;
                    if (px < 8 and n.mask & 0x04 == 0) continue;
                    sp[px] = 0x10 + (attr & 3) * 4 + p;
                    behind[px] = attr & 0x20 != 0;
                    zero[px] = i == 0;
                }
            }
        }
        for (row, 0..) |*o, x| {
            if (zero[x] and bg[x] != 0 and x != 255 and n.mask & 0x18 == 0x18) n.status |= 0x40;
            const i: u8 = if (sp[x] != 0 and (bg[x] == 0 or !behind[x])) sp[x] else bg[x];
            o.* = n.pal[palIndex(i)];
        }
    }
};

// ---- The colors and the PNG ----

/// The RGB of each of the 64 colors, from the NTSC signal of the 2C02:
/// for each of 12 phases of the color carrier the signal is at the high
/// level of the luma when the phase is in the half of the hue, else at
/// the low level. Hue 0 is the high level, hue 13 the low level, and
/// hues 14 and 15 are black. The mean of the 12 samples is Y; the sums
/// with the cosine and the sine of the phase are I and Q.
pub const rgb: [64][3]u8 = blk: {
    @setEvalBranchQuota(100_000);
    const lo = [4]f64{ 0.228, 0.312, 0.552, 0.880 };
    const hi = [4]f64{ 0.616, 0.840, 1.100, 1.100 };
    const black = 0.312;
    const white = 1.100;
    var out: [64][3]u8 = undefined;
    for (0..64) |c| {
        const hue = c & 15;
        const luma = c >> 4;
        var y: f64 = 0;
        var i: f64 = 0;
        var q: f64 = 0;
        for (0..12) |p| {
            const on = switch (hue) {
                0 => true,
                13, 14, 15 => false,
                else => (hue + p) % 12 < 6,
            };
            var s = if (on) hi[luma] else lo[luma];
            if (hue >= 14) s = black;
            s = (s - black) / (white - black);
            const ph = std.math.pi * (@as(f64, @floatFromInt(p)) + 3.5) / 6.0;
            y += s / 12.0;
            i += s * @cos(ph) / 12.0;
            q += s * @sin(ph) / 12.0;
        }
        const r = y + 0.946882 * i + 0.623557 * q;
        const g = y - 0.274788 * i - 0.635691 * q;
        const b = y - 1.108545 * i + 1.709007 * q;
        for ([3]f64{ r, g, b }, 0..) |v, k| {
            const x = @max(0.0, @min(1.0, v));
            out[c][k] = @intFromFloat(@round(x * 255.0));
        }
    }
    break :blk out;
};

/// A PNG of a frame: 8-bit RGB, deflate with stored blocks.
pub fn toPng(a: std.mem.Allocator, fb: *const [240 * 256]u8) ![]u8 {
    const w = 256;
    const h = 240;
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(a);
    for (0..h) |y| {
        try raw.append(a, 0);
        for (0..w) |x| try raw.appendSlice(a, &rgb[fb[y * w + x] & 0x3f]);
    }
    var z: std.ArrayList(u8) = .empty;
    defer z.deinit(a);
    try z.appendSlice(a, &.{ 0x78, 0x01 });
    var off: usize = 0;
    while (off < raw.items.len) {
        const n: u16 = @intCast(@min(65535, raw.items.len - off));
        const last = off + n == raw.items.len;
        try z.appendSlice(a, &.{ @intFromBool(last), @truncate(n), @intCast(n >> 8), @truncate(~n), @intCast(~n >> 8) });
        try z.appendSlice(a, raw.items[off..][0..n]);
        off += n;
    }
    const ad = std.hash.Adler32.hash(raw.items);
    try z.appendSlice(a, &.{ @intCast(ad >> 24), @truncate(ad >> 16), @truncate(ad >> 8), @truncate(ad) });
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, "\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], w, .big);
    std.mem.writeInt(u32, ihdr[4..8], h, .big);
    ihdr[8..13].* = .{ 8, 2, 0, 0, 0 };
    try chunk(a, &out, "IHDR", &ihdr);
    try chunk(a, &out, "IDAT", z.items);
    try chunk(a, &out, "IEND", "");
    return out.toOwnedSlice(a);
}

fn chunk(a: std.mem.Allocator, out: *std.ArrayList(u8), kind: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    try out.appendSlice(a, &len);
    try out.appendSlice(a, kind);
    try out.appendSlice(a, data);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    var c: [4]u8 = undefined;
    std.mem.writeInt(u32, &c, crc.final(), .big);
    try out.appendSlice(a, &c);
}

test "the palette: red, green, blue, white, black" {
    const r = rgb[0x16];
    try std.testing.expect(r[0] > r[1] and r[0] > r[2]);
    const g = rgb[0x2a];
    try std.testing.expect(g[1] > g[0] and g[1] > g[2]);
    const b = rgb[0x12];
    try std.testing.expect(b[2] > b[0] and b[2] > b[1]);
    try std.testing.expect(rgb[0x30][0] > 240 and rgb[0x30][2] > 240);
    try std.testing.expectEqual(@as(u8, 0), rgb[0x0f][0]);
}
