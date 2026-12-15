//! The simulator of the Raspberry Pi Zero 2 W for the tests of the
//! compiled subset: an interpreter of the AArch64 instructions that
//! `gen.zig` emits, on core 0, with models of the GPIO, the PL011 UART,
//! and the system timer of the BCM2710A1.
//!
//! The RAM starts at address 0 and holds the image at 0x80000, as the
//! firmware of the GPU loads `kernel8.img`. An access at the peripheral
//! base (0x3F000000) goes to the models; each other address outside the
//! RAM stops the run with `fault`. `step` decodes one word by its fixed
//! bits: the moves of a wide immediate, add and subtract with an
//! immediate or a shifted register, the logic of a shifted register,
//! the multiplies and the divide, the bitfield moves, csel and csinc,
//! the branches, the loads and the stores of 8, 32, and 64 bits, the
//! pairs, adr, `mrs MPIDR_EL1`, `wfe`, and `nop`. Each other word stops
//! the run with `undefined`, so a generator that emits a new form fails
//! its tests until this file knows it.
//!
//! The clock of the board is the count of instructions: the system
//! timer counts one microsecond for each `per_us` instructions. `wfe`
//! on core 0 ends the run; the code of the stop is in x0.
//!
//! The GPIO follows the BCM2835 peripheral manual: three bits of
//! GPFSEL for each pin, GPSET and GPCLR for the levels of the outputs,
//! GPLEV for the levels. A pull set through GPPUD and GPPUDCLK holds an
//! input high or low; a pin that something outside drives reads that
//! level. An output reads its own level.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");

pub const Stop = enum { halt, cycles, fault, undefined };

pub const Cpu = struct {
    gpa: std.mem.Allocator,
    x: [32]u64 = @splat(0),
    sp: u64 = 0,
    pc: u64 = board.load_addr,
    n: bool = false,
    z: bool = false,
    c: bool = false,
    v: bool = false,
    ram: []u8,
    cycles: u64 = 0,
    per_us: u64 = 100,
    out: std.ArrayList(u8) = .empty,
    in: []const u8 = "",
    in_at: usize = 0,
    fault_addr: u64 = 0,
    // The GPIO.
    fsel: [6]u32 = @splat(0),
    level: u64 = 0,
    pull: [54]u2 = @splat(0),
    pud: u2 = 0,
    drive_mask: u64 = 0,
    drive_level: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, ram_size: usize) !Cpu {
        const ram = try gpa.alloc(u8, ram_size);
        @memset(ram, 0);
        return .{ .gpa = gpa, .ram = ram };
    }

    pub fn deinit(c: *Cpu) void {
        c.gpa.free(c.ram);
        c.out.deinit(c.gpa);
    }

    pub fn load(c: *Cpu, addr: u64, bytes: []const u8) void {
        @memcpy(c.ram[addr..][0..bytes.len], bytes);
    }

    /// Drives `pin` from outside to `lv`, or stops the drive with null.
    pub fn drive(c: *Cpu, pin: u6, lv: ?u1) void {
        const bit = @as(u64, 1) << pin;
        if (lv) |l| {
            c.drive_mask |= bit;
            if (l == 1) c.drive_level |= bit else c.drive_level &= ~bit;
        } else c.drive_mask &= ~bit;
    }

    pub fn mode(c: *const Cpu, pin: u6) u3 {
        return @truncate(c.fsel[pin / 10] >> @intCast(3 * @as(u32, pin % 10)));
    }

    /// The level of a pin as GPLEV reads it.
    pub fn pinLevel(c: *const Cpu, pin: u6) u1 {
        const bit = @as(u64, 1) << pin;
        if (c.mode(pin) == 1) return @intFromBool(c.level & bit != 0);
        if (c.drive_mask & bit != 0) return @intFromBool(c.drive_level & bit != 0);
        return @intFromBool(c.pull[pin] == 2);
    }

    fn reg(c: *const Cpu, r: u5) u64 {
        return if (r == 31) 0 else c.x[r];
    }

    fn regSp(c: *const Cpu, r: u5) u64 {
        return if (r == 31) c.sp else c.x[r];
    }

    fn set(c: *Cpu, r: u5, v: u64) void {
        if (r != 31) c.x[r] = v;
    }

    fn setSp(c: *Cpu, r: u5, v: u64) void {
        if (r == 31) c.sp = v else c.x[r] = v;
    }

    fn cond(c: *const Cpu, k: u4) bool {
        const r = switch (k >> 1) {
            0 => c.z,
            1 => c.c,
            2 => c.n,
            3 => c.v,
            4 => c.c and !c.z,
            5 => c.n == c.v,
            6 => c.n == c.v and !c.z,
            else => true,
        };
        return if (k & 1 == 1 and k != 15) !r else r;
    }

    fn addFlags(c: *Cpu, a: u64, b: u64, carry: u1) u64 {
        const u = @as(u128, a) + b + carry;
        const s = @as(i128, @as(i64, @bitCast(a))) + @as(i64, @bitCast(b)) + carry;
        const r: u64 = @truncate(u);
        c.n = r >> 63 == 1;
        c.z = r == 0;
        c.c = u >> 64 != 0;
        c.v = s != @as(i64, @bitCast(r));
        return r;
    }

    fn shifted(v: u64, sh: u2, amount: u6) u64 {
        return switch (sh) {
            0 => v << amount,
            1 => v >> amount,
            2 => @bitCast(@as(i64, @bitCast(v)) >> amount),
            3 => std.math.rotr(u64, v, amount),
        };
    }

    // ---- Memory ----

    fn ramAt(c: *Cpu, addr: u64, n: usize) ?[]u8 {
        if (addr % n != 0 or addr + n > c.ram.len) return null;
        return c.ram[addr..][0..n];
    }

    fn read(c: *Cpu, addr: u64, n: usize) ?u64 {
        if (addr >= board.periph and addr < board.periph + 0x1000000) {
            if (n != 4 or addr % 4 != 0) return null;
            return c.mmioRead(addr - board.periph);
        }
        const m = c.ramAt(addr, n) orelse return null;
        return switch (n) {
            1 => m[0],
            4 => std.mem.readInt(u32, m[0..4], .little),
            else => std.mem.readInt(u64, m[0..8], .little),
        };
    }

    fn write(c: *Cpu, addr: u64, n: usize, v: u64) bool {
        if (addr >= board.periph and addr < board.periph + 0x1000000) {
            if (n != 4 or addr % 4 != 0) return false;
            c.mmioWrite(addr - board.periph, @truncate(v));
            return true;
        }
        const m = c.ramAt(addr, n) orelse return false;
        switch (n) {
            1 => m[0] = @truncate(v),
            4 => std.mem.writeInt(u32, m[0..4], @truncate(v), .little),
            else => std.mem.writeInt(u64, m[0..8], v, .little),
        }
        return true;
    }

    fn micros(c: *const Cpu) u64 {
        return c.cycles / c.per_us;
    }

    fn mmioRead(c: *Cpu, off: u64) u32 {
        const g = board.gpio_off;
        return switch (off) {
            board.timer_off + 4 => @truncate(c.micros()),
            board.timer_off + 8 => @truncate(c.micros() >> 32),
            g + 0x00, g + 0x04, g + 0x08, g + 0x0C, g + 0x10, g + 0x14 => c.fsel[(off - g) / 4],
            g + 0x34, g + 0x38 => blk: {
                var v: u64 = 0;
                for (0..54) |p| v |= @as(u64, c.pinLevel(@intCast(p))) << @intCast(p);
                break :blk @truncate(if (off == g + 0x34) v else v >> 32);
            },
            board.uart_off + 0x00 => blk: {
                if (c.in_at >= c.in.len) break :blk 0;
                c.in_at += 1;
                break :blk c.in[c.in_at - 1];
            },
            // FR: the FIFO to send is never full; RXFE when no input.
            board.uart_off + 0x18 => if (c.in_at >= c.in.len) 0x10 else 0,
            else => 0,
        };
    }

    fn mmioWrite(c: *Cpu, off: u64, v: u32) void {
        const g = board.gpio_off;
        switch (off) {
            g + 0x00, g + 0x04, g + 0x08, g + 0x0C, g + 0x10, g + 0x14 => c.fsel[(off - g) / 4] = v,
            g + 0x1C => c.level |= v,
            g + 0x20 => c.level |= @as(u64, v & 0x3FFFFF) << 32,
            g + 0x28 => c.level &= ~@as(u64, v),
            g + 0x2C => c.level &= ~(@as(u64, v & 0x3FFFFF) << 32),
            g + 0x94 => c.pud = @truncate(v),
            g + 0x98, g + 0x9C => {
                const base: u6 = if (off == g + 0x98) 0 else 32;
                for (0..32) |i| if (v >> @intCast(i) & 1 == 1 and base + i < 54) {
                    c.pull[base + i] = c.pud;
                };
            },
            board.uart_off + 0x00 => c.out.append(c.gpa, @truncate(v)) catch {},
            else => {},
        }
    }

    // ---- Execution ----

    /// Runs until `wfe`, a fault, or `max` instructions in all.
    pub fn run(c: *Cpu, max: u64) Stop {
        while (c.cycles < max) {
            if (c.step()) |st| return st;
        }
        return .cycles;
    }

    fn fault(c: *Cpu, addr: u64) Stop {
        c.fault_addr = addr;
        return .fault;
    }

    fn step(c: *Cpu) ?Stop {
        const w: u32 = @truncate(c.read(c.pc, 4) orelse return c.fault(c.pc));
        c.cycles += 1;
        const rd: u5 = @truncate(w);
        const rn: u5 = @truncate(w >> 5);
        const rm: u5 = @truncate(w >> 16);
        var next = c.pc + 4;
        defer c.pc = next;
        if (w == 0xD503201F) return null; // nop
        if (w == 0xD503205F) return .halt; // wfe
        if (w & 0xFFFFFFE0 == 0xD53800A0) {
            c.set(rd, 0x80000000); // mrs MPIDR_EL1: core 0
            return null;
        }
        switch (w & 0xFF800000) {
            0xD2800000, 0x92800000, 0xF2800000 => {
                const hw: u6 = @intCast((w >> 21 & 3) * 16);
                const imm = @as(u64, w >> 5 & 0xFFFF) << hw;
                switch (w & 0xFF800000) {
                    0xD2800000 => c.set(rd, imm),
                    0x92800000 => c.set(rd, ~imm),
                    else => c.set(rd, (c.reg(rd) & ~(@as(u64, 0xFFFF) << hw)) | imm),
                }
                return null;
            },
            else => {},
        }
        switch (w & 0xFF000000) {
            // add, adds, sub, subs with an immediate.
            0x91000000, 0xB1000000, 0xD1000000, 0xF1000000 => {
                var imm: u64 = w >> 10 & 0xFFF;
                if (w >> 22 & 1 == 1) imm <<= 12;
                const a = c.regSp(rn);
                const sub = w & 0x40000000 != 0;
                const flags = w & 0x20000000 != 0;
                const r = if (flags) c.addFlags(a, if (sub) ~imm else imm, @intFromBool(sub)) else if (sub) a -% imm else a +% imm;
                if (flags) c.set(rd, r) else c.setSp(rd, r);
                return null;
            },
            // The shifted-register forms.
            0x8B000000, 0xAB000000, 0xCB000000, 0xEB000000, 0x8A000000, 0xAA000000, 0xCA000000 => {
                if (w & 0x00200000 != 0) return .undefined;
                const b = shifted(c.reg(rm), @truncate(w >> 22), @truncate(w >> 10));
                const a = c.reg(rn);
                const r = switch (w & 0xFF000000) {
                    0x8B000000 => a +% b,
                    0xAB000000 => c.addFlags(a, b, 0),
                    0xCB000000 => a -% b,
                    0xEB000000 => c.addFlags(a, ~b, 1),
                    0x8A000000 => a & b,
                    0xAA000000 => a | b,
                    else => a ^ b,
                };
                c.set(rd, r);
                return null;
            },
            0xB4000000, 0xB5000000, 0x34000000, 0x35000000 => {
                const v = if (w & 0x80000000 != 0) c.reg(rd) else c.reg(rd) & 0xFFFFFFFF;
                if ((v == 0) == (w & 0x01000000 == 0)) next = branch(c.pc, w >> 5 & 0x7FFFF, 19);
                return null;
            },
            0x54000000 => {
                if (w & 0x10 != 0) return .undefined;
                if (c.cond(@truncate(w))) next = branch(c.pc, w >> 5 & 0x7FFFF, 19);
                return null;
            },
            else => {},
        }
        switch (w & 0xFC000000) {
            0x14000000 => {
                next = branch(c.pc, w & 0x3FFFFFF, 26);
                return null;
            },
            0x94000000 => {
                c.x[30] = c.pc + 4;
                next = branch(c.pc, w & 0x3FFFFFF, 26);
                return null;
            },
            else => {},
        }
        if (w & 0x9F000000 == 0x10000000) {
            // adr
            const imm: u21 = @truncate((w >> 5 & 0x7FFFF) << 2 | (w >> 29 & 3));
            c.set(rd, c.pc +% @as(u64, @bitCast(@as(i64, @as(i21, @bitCast(imm))))));
            return null;
        }
        switch (w & 0xFFFFFC1F) {
            0xD61F0000 => {
                next = c.reg(rn);
                return null;
            },
            0xD63F0000 => {
                const t = c.reg(rn);
                c.x[30] = c.pc + 4;
                next = t;
                return null;
            },
            0xD65F0000 => {
                next = c.reg(rn);
                return null;
            },
            else => {},
        }
        switch (w & 0xFFE0FC00) {
            0x9B407C00 => {
                const p = @as(i128, @as(i64, @bitCast(c.reg(rn)))) * @as(i64, @bitCast(c.reg(rm)));
                c.set(rd, @truncate(@as(u128, @bitCast(p)) >> 64));
                return null;
            },
            0x9AC00C00 => {
                const a: i64 = @bitCast(c.reg(rn));
                const b: i64 = @bitCast(c.reg(rm));
                const q: i64 = if (b == 0) 0 else if (a == std.math.minInt(i64) and b == -1) a else @divTrunc(a, b);
                c.set(rd, @bitCast(q));
                return null;
            },
            0x9AC02000, 0x9AC02400, 0x9AC02800, 0x9AC02C00 => {
                c.set(rd, shifted(c.reg(rn), @truncate(w >> 10), @truncate(c.reg(rm))));
                return null;
            },
            else => {},
        }
        switch (w & 0xFFE08000) {
            0x9B000000, 0x9B008000 => {
                const ra: u5 = @truncate(w >> 10);
                const p = c.reg(rn) *% c.reg(rm);
                c.set(rd, if (w & 0x8000 == 0) c.reg(ra) +% p else c.reg(ra) -% p);
                return null;
            },
            else => {},
        }
        switch (w & 0xFFE00C00) {
            0x9A800000, 0x9A800400 => {
                const k: u4 = @truncate(w >> 12);
                const r = if (c.cond(k)) c.reg(rn) else if (w & 0x400 != 0) c.reg(rm) +% 1 else c.reg(rm);
                c.set(rd, r);
                return null;
            },
            // ldur, stur of 64 bits.
            0xF8400000, 0xF8000000 => {
                const off: i64 = @as(i9, @bitCast(@as(u9, @truncate(w >> 12))));
                return c.mem(w & 0x00400000 != 0, 8, c.regSp(rn) +% @as(u64, @bitCast(off)), rd);
            },
            else => {},
        }
        switch (w & 0xFFC00000) {
            // sbfm, ubfm (64-bit): asr, lsl, lsr with an immediate.
            0x93400000, 0xD3400000 => {
                const immr: u6 = @truncate(w >> 16);
                const imms: u6 = @truncate(w >> 10);
                const src = c.reg(rn);
                const signed = w & 0xFFC00000 == 0x93400000;
                var r: u64 = undefined;
                if (imms >= immr) {
                    // Extract bits immr..imms to the bottom.
                    const width: u7 = @as(u7, imms) - immr + 1;
                    const f = src >> immr;
                    const mask: u64 = if (width == 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(width)) - 1;
                    r = f & mask;
                    if (signed and width < 64 and (r >> @intCast(width - 1)) & 1 == 1) r |= ~mask;
                } else {
                    // Insert bits 0..imms at 64 - immr.
                    const width: u7 = @as(u7, imms) + 1;
                    const mask: u64 = (@as(u64, 1) << @intCast(width)) - 1;
                    const pos: u6 = @intCast(@as(u7, 64) - immr);
                    r = (src & mask) << pos;
                    if (signed and (src >> imms) & 1 == 1) r |= ~((@as(u64, 1) << @intCast(@as(u7, pos) + width)) - 1);
                }
                c.set(rd, r);
                return null;
            },
            // ldr, str with a scaled unsigned offset: 64, 32, 8 bits.
            0xF9400000, 0xF9000000, 0xB9400000, 0xB9000000, 0x39400000, 0x39000000 => {
                const n: usize = switch (w >> 30) {
                    3 => 8,
                    2 => 4,
                    else => 1,
                };
                const off = (w >> 10 & 0xFFF) * n;
                return c.mem(w & 0x00400000 != 0, n, c.regSp(rn) +% off, rd);
            },
            else => {},
        }
        switch (w & 0xFFE0FC00) {
            0xF8606800, 0xF8206800, 0x38606800, 0x38206800 => {
                const n: usize = if (w >> 30 == 3) 8 else 1;
                return c.mem(w & 0x00400000 != 0, n, c.regSp(rn) +% c.reg(rm), rd);
            },
            else => {},
        }
        if (w & 0xFE000000 == 0xA8000000) {
            // stp, ldp of 64 bits: post-index, offset, pre-index.
            const md = w >> 23 & 3;
            const off: i64 = @as(i64, @as(i7, @bitCast(@as(u7, @truncate(w >> 15))))) * 8;
            const rt2: u5 = @truncate(w >> 10);
            const base = c.regSp(rn);
            const addr = if (md == 1) base else base +% @as(u64, @bitCast(off));
            const ld = w & 0x00400000 != 0;
            if (md == 0) return .undefined;
            if (ld) {
                const a = c.read(addr, 8) orelse return c.fault(addr);
                const b = c.read(addr + 8, 8) orelse return c.fault(addr + 8);
                c.set(rd, a);
                c.set(rt2, b);
            } else {
                const a = c.reg(rd);
                const b = c.reg(rt2);
                if (!c.write(addr, 8, a)) return c.fault(addr);
                if (!c.write(addr + 8, 8, b)) return c.fault(addr + 8);
            }
            if (md != 2) c.setSp(rn, base +% @as(u64, @bitCast(off)));
            return null;
        }
        return .undefined;
    }

    fn mem(c: *Cpu, ld: bool, n: usize, addr: u64, rt: u5) ?Stop {
        if (ld) {
            c.set(rt, c.read(addr, n) orelse return c.fault(addr));
        } else if (!c.write(addr, n, c.reg(rt))) return c.fault(addr);
        return null;
    }

    fn branch(pc: u64, field: u32, comptime bits: u7) u64 {
        const sh: u6 = @intCast(64 - bits);
        const off: i64 = @as(i64, @bitCast(@as(u64, field) << sh)) >> sh;
        return pc +% @as(u64, @bitCast(off * 4));
    }
};

const testing = std.testing;
const a64 = @import("../jit/a64.zig");

test "pizero sim: arithmetic, flags, a loop, and a store" {
    var s = a64.Asm.init(testing.allocator);
    defer s.deinit();
    // x0 = sum of 1..10; [0x1000] = x0; x1 = -1 >> 1 (asr); wfe.
    try s.movImm(.x0, 0);
    try s.movImm(.x2, 10);
    const top = try s.newLabel();
    s.bind(top);
    try s.opR(.add, .x0, .x0, .x2, .lsl, 0);
    try s.subsI(.x2, .x2, 1, false);
    try s.bcond(.ne, top);
    try s.movImm(.x3, 0x1000);
    try s.strU(.x, .{ .r = .x0 }, .x3, 0);
    try s.movImm(.x1, -1);
    try s.asrI(.x1, .x1, 1);
    try s.lslI(.x4, .x0, 4);
    try s.word(0xD503205F);
    try s.finish();
    var c = try Cpu.init(testing.allocator, 0x100000);
    defer c.deinit();
    c.load(board.load_addr, s.bytes());
    try testing.expectEqual(Stop.halt, c.run(10_000));
    try testing.expectEqual(@as(u64, 55), c.x[0]);
    try testing.expectEqual(@as(u64, 55), std.mem.readInt(u64, c.ram[0x1000..][0..8], .little));
    try testing.expectEqual(~@as(u64, 0), c.x[1]);
    try testing.expectEqual(@as(u64, 55 * 16), c.x[4]);
}
