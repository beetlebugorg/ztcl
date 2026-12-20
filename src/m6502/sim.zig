//! A simulator of the NMOS 6502 that counts cycles, for the tests of the
//! 6502 back end (docs/dev/6502-plan.md).
//!
//! The core runs the 151 documented opcodes of the decode table of
//! enc.zig, with the cycles of the table, one more cycle when an indexed
//! read crosses a page, and one or two more for a branch that is taken.
//! ADC and SBC follow the decimal mode of the NMOS part. JMP (ind) keeps
//! the bug of the NMOS part: the high byte of the pointer comes from the
//! same page. An opcode that is not documented stops the run.
//!
//! The machine around the core is the part of a Commodore 64 or 128 that
//! a compiled program uses. The memory is 64 KB of RAM. A JSR to CHROUT
//! ($FFD2) is a trap: the byte in A goes to the output as ASCII, and the
//! trap returns as an RTS. A write to the SID ($D400 to $D41C) is kept
//! with its cycle in `sid`. An RTS with an empty stack is the return to
//! BASIC, and ends the run.
//!
//! With `nes` set, the machine is an NES (nes_sim.zig): the 2A03 has no
//! decimal mode, the 2 KB of RAM repeat up to $1FFF, the PPU and the
//! I/O are at $2000 to $401F, and a write to the ROM goes to the mapper.
//! The NMI of the PPU interrupts the code between two instructions. A
//! write to $401F puts a byte in the output, $401E ends the run, and
//! $401D marks the start (1) and the end (0) of the work of a frame.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const nes_sim = @import("nes_sim.zig");

pub const Stop = enum { done, cycles, brk, bad_op, frames };

pub const SidWrite = struct { cycle: u64, reg: u8, value: u8 };

pub const chrout: u16 = 0xffd2;

const C: u8 = 0x01;
const Z: u8 = 0x02;
const I: u8 = 0x04;
const D: u8 = 0x08;
const B: u8 = 0x10;
const U: u8 = 0x20;
const V: u8 = 0x40;
const N: u8 = 0x80;

pub const Cpu = struct {
    gpa: std.mem.Allocator,
    mem: *[0x10000]u8,
    a: u8 = 0,
    x: u8 = 0,
    y: u8 = 0,
    s: u8 = 0xff,
    p: u8 = U | I,
    pc: u16 = 0,
    cycles: u64 = 0,
    out: std.ArrayList(u8) = .empty,
    /// The writes to the SID, when not null.
    sid: ?*std.ArrayList(SidWrite) = null,
    /// The opcode of a `bad_op` stop.
    bad: u8 = 0,
    /// The cycles of the instructions at each address, when not null.
    profile: ?*[0x10000]u64 = null,
    /// The NES around the CPU, when not null.
    nes: ?*nes_sim.Nes = null,
    /// The end of a run on the NES: a write to $401E.
    halt: bool = false,
    /// The most frames of a run on the NES, or 0 for no limit.
    max_frames: u64 = 0,

    pub fn init(gpa: std.mem.Allocator) !Cpu {
        const m = try gpa.create([0x10000]u8);
        @memset(m, 0);
        return .{ .gpa = gpa, .mem = m };
    }

    pub fn deinit(self: *Cpu) void {
        self.gpa.destroy(self.mem);
        self.out.deinit(self.gpa);
    }

    pub fn load(self: *Cpu, at: u16, bytes: []const u8) error{Range}!void {
        if (@as(u32, at) + bytes.len > 0x10000) return error.Range;
        @memcpy(self.mem[at..][0..bytes.len], bytes);
    }

    fn rd(self: *Cpu, addr: u16) u8 {
        if (self.nes) |n| {
            if (addr < 0x2000) return self.mem[addr & 0x07ff];
            if (addr < 0x4020) return n.read(addr, self.cycles);
        }
        return self.mem[addr];
    }

    fn wr(self: *Cpu, addr: u16, v: u8) void {
        if (self.nes) |n| {
            if (addr < 0x2000) {
                self.mem[addr & 0x07ff] = v;
            } else if (addr == 0x401f) {
                self.putByte(v);
            } else if (addr == 0x401e) {
                self.halt = true;
            } else if (addr == 0x401d) {
                n.mark(v, self.cycles);
            } else if (addr < 0x4020) {
                self.cycles += n.write(addr, v, self.cycles, self.mem);
            } else if (addr >= 0x8000) {
                if (n.romWrite(v, self.mem[addr])) |bank| @memcpy(self.mem[0x8000..0xc000], bank);
            }
            return;
        }
        if (addr >= 0xd400 and addr <= 0xd41c) {
            if (self.sid) |l| l.append(self.gpa, .{ .cycle = self.cycles, .reg = @intCast(addr - 0xd400), .value = v }) catch {};
        }
        self.mem[addr] = v;
    }

    fn rd16(self: *Cpu, addr: u16) u16 {
        return @as(u16, self.rd(addr)) | @as(u16, self.rd(addr +% 1)) << 8;
    }

    fn push(self: *Cpu, v: u8) void {
        self.mem[0x100 | @as(u16, self.s)] = v;
        self.s -%= 1;
    }

    fn pull(self: *Cpu) u8 {
        self.s +%= 1;
        return self.mem[0x100 | @as(u16, self.s)];
    }

    fn nz(self: *Cpu, v: u8) void {
        self.p = (self.p & ~(N | Z)) | (v & N) | (if (v == 0) Z else 0);
    }

    fn flag(self: *Cpu, f: u8, on: bool) void {
        if (on) self.p |= f else self.p &= ~f;
    }

    /// Runs until a stop, or until `limit` cycles in all.
    pub fn run(self: *Cpu, limit: u64) Stop {
        while (self.cycles < limit) {
            const pc0 = self.pc;
            const c0 = self.cycles;
            const s = self.step();
            if (self.profile) |p| p[pc0] += self.cycles - c0;
            if (s) |x| return x;
            if (self.nes) |n| {
                if (self.halt) return .done;
                n.catchUp(self.cycles);
                if (self.max_frames != 0 and n.frames >= self.max_frames) return .frames;
                if (n.nmi) {
                    n.nmi = false;
                    self.push(@intCast(self.pc >> 8));
                    self.push(@truncate(self.pc));
                    self.push((self.p & ~B) | U);
                    self.p |= I;
                    self.pc = self.rd16(0xfffa);
                    self.cycles += 7;
                }
            }
        }
        return .cycles;
    }

    pub fn step(self: *Cpu) ?Stop {
        if (self.pc == chrout and self.nes == null) {
            self.putByte(self.a);
            self.cycles += 40;
            return self.rts();
        }
        const opb = self.rd(self.pc);
        const e = enc.decode[opb] orelse {
            self.bad = opb;
            return .bad_op;
        };
        const at = self.pc +% 1;
        self.pc +%= 1 + @as(u16, e.mode.len());
        self.cycles += e.cycles;
        // The address of the operand.
        var addr: u16 = 0;
        switch (e.mode) {
            .imp, .acc, .imm, .rel => {},
            .zp => addr = self.rd(at),
            .zpx => addr = self.rd(at) +% self.x,
            .zpy => addr = self.rd(at) +% self.y,
            .abs => addr = self.rd16(at),
            .absx, .absy => {
                const base = self.rd16(at);
                addr = base +% (if (e.mode == .absx) self.x else self.y);
                if (e.page and (base & 0xff00) != (addr & 0xff00)) self.cycles += 1;
            },
            .ind => {
                const ptr = self.rd16(at);
                const hi_at = (ptr & 0xff00) | ((ptr +% 1) & 0x00ff);
                addr = @as(u16, self.rd(ptr)) | @as(u16, self.rd(hi_at)) << 8;
            },
            .indx => {
                const z = self.rd(at) +% self.x;
                addr = @as(u16, self.rd(z)) | @as(u16, self.rd(z +% 1)) << 8;
            },
            .indy => {
                const z = self.rd(at);
                const base = @as(u16, self.rd(z)) | @as(u16, self.rd(z +% 1)) << 8;
                addr = base +% self.y;
                if (e.page and (base & 0xff00) != (addr & 0xff00)) self.cycles += 1;
            },
        }
        const val = struct {
            fn get(c: *Cpu, m: enc.Mode, a: u16, ip: u16) u8 {
                return switch (m) {
                    .imm => c.rd(ip),
                    .acc => c.a,
                    else => c.rd(a),
                };
            }
        }.get;
        switch (e.op) {
            .lda => {
                self.a = val(self, e.mode, addr, at);
                self.nz(self.a);
            },
            .ldx => {
                self.x = val(self, e.mode, addr, at);
                self.nz(self.x);
            },
            .ldy => {
                self.y = val(self, e.mode, addr, at);
                self.nz(self.y);
            },
            .sta => self.wr(addr, self.a),
            .stx => self.wr(addr, self.x),
            .sty => self.wr(addr, self.y),
            .ora => {
                self.a |= val(self, e.mode, addr, at);
                self.nz(self.a);
            },
            .@"and" => {
                self.a &= val(self, e.mode, addr, at);
                self.nz(self.a);
            },
            .eor => {
                self.a ^= val(self, e.mode, addr, at);
                self.nz(self.a);
            },
            .adc => self.adc(val(self, e.mode, addr, at)),
            .sbc => self.sbc(val(self, e.mode, addr, at)),
            .cmp => self.compare(self.a, val(self, e.mode, addr, at)),
            .cpx => self.compare(self.x, val(self, e.mode, addr, at)),
            .cpy => self.compare(self.y, val(self, e.mode, addr, at)),
            .bit => {
                const m = self.rd(addr);
                self.p = (self.p & ~(N | V | Z)) | (m & (N | V)) | (if (self.a & m == 0) Z else 0);
            },
            .asl, .lsr, .rol, .ror => {
                const m = val(self, e.mode, addr, at);
                const cin: u8 = self.p & C;
                const r: u8 = switch (e.op) {
                    .asl => m << 1,
                    .lsr => m >> 1,
                    .rol => (m << 1) | cin,
                    else => (m >> 1) | (cin << 7),
                };
                self.flag(C, if (e.op == .asl or e.op == .rol) m & 0x80 != 0 else m & 1 != 0);
                self.nz(r);
                if (e.mode == .acc) self.a = r else self.wr(addr, r);
            },
            .inc, .dec => {
                const r = if (e.op == .inc) self.rd(addr) +% 1 else self.rd(addr) -% 1;
                self.nz(r);
                self.wr(addr, r);
            },
            .inx => {
                self.x +%= 1;
                self.nz(self.x);
            },
            .dex => {
                self.x -%= 1;
                self.nz(self.x);
            },
            .iny => {
                self.y +%= 1;
                self.nz(self.y);
            },
            .dey => {
                self.y -%= 1;
                self.nz(self.y);
            },
            .tax => {
                self.x = self.a;
                self.nz(self.x);
            },
            .tay => {
                self.y = self.a;
                self.nz(self.y);
            },
            .txa => {
                self.a = self.x;
                self.nz(self.a);
            },
            .tya => {
                self.a = self.y;
                self.nz(self.a);
            },
            .tsx => {
                self.x = self.s;
                self.nz(self.x);
            },
            .txs => self.s = self.x,
            .pha => self.push(self.a),
            .php => self.push(self.p | B | U),
            .pla => {
                self.a = self.pull();
                self.nz(self.a);
            },
            .plp => self.p = (self.pull() & ~B) | U,
            .clc => self.p &= ~C,
            .sec => self.p |= C,
            .cli => self.p &= ~I,
            .sei => self.p |= I,
            .clv => self.p &= ~V,
            .cld => self.p &= ~D,
            .sed => self.p |= D,
            .nop => {},
            .jmp => self.pc = addr,
            .jsr => {
                const ret = self.pc -% 1;
                self.push(@intCast(ret >> 8));
                self.push(@truncate(ret));
                self.pc = addr;
            },
            .rts => return self.rts(),
            .rti => {
                self.p = (self.pull() & ~B) | U;
                const lo = self.pull();
                self.pc = @as(u16, lo) | @as(u16, self.pull()) << 8;
            },
            .brk => return .brk,
            .bpl, .bmi, .bvc, .bvs, .bcc, .bcs, .bne, .beq => {
                const take = switch (e.op) {
                    .bpl => self.p & N == 0,
                    .bmi => self.p & N != 0,
                    .bvc => self.p & V == 0,
                    .bvs => self.p & V != 0,
                    .bcc => self.p & C == 0,
                    .bcs => self.p & C != 0,
                    .bne => self.p & Z == 0,
                    else => self.p & Z != 0,
                };
                if (take) {
                    const off: i8 = @bitCast(self.rd(at));
                    const to: u16 = @bitCast(@as(i16, @bitCast(self.pc)) +% off);
                    self.cycles += if ((to & 0xff00) != (self.pc & 0xff00)) 2 else 1;
                    self.pc = to;
                }
            },
        }
        return null;
    }

    /// An RTS; with an empty stack, the return to BASIC.
    fn rts(self: *Cpu) ?Stop {
        if (self.s >= 0xfe) return .done;
        const lo = self.pull();
        self.pc = (@as(u16, lo) | @as(u16, self.pull()) << 8) +% 1;
        return null;
    }

    fn compare(self: *Cpu, r: u8, m: u8) void {
        self.flag(C, r >= m);
        self.nz(r -% m);
    }

    fn adc(self: *Cpu, m: u8) void {
        const cin: u16 = self.p & C;
        const bin: u16 = @as(u16, self.a) + m + cin;
        if (self.p & D == 0 or self.nes != null) {
            self.flag(V, (~(self.a ^ m) & (self.a ^ @as(u8, @truncate(bin)))) & 0x80 != 0);
            self.flag(C, bin > 0xff);
            self.a = @truncate(bin);
            self.nz(self.a);
            return;
        }
        // The decimal mode of the NMOS part: Z from the binary sum, N
        // and V from the sum after the low digit is adjusted.
        var lo: u16 = (self.a & 0x0f) + (m & 0x0f) + cin;
        if (lo > 9) lo += 6;
        var hi: u16 = (self.a >> 4) + (m >> 4) + @as(u16, if (lo > 0x0f) 1 else 0);
        self.flag(Z, bin & 0xff == 0);
        self.flag(N, hi & 0x08 != 0);
        self.flag(V, (~(self.a ^ m) & (self.a ^ @as(u8, @truncate(hi << 4)))) & 0x80 != 0);
        if (hi > 9) hi += 6;
        self.flag(C, hi > 0x0f);
        self.a = @truncate((hi << 4) | (lo & 0x0f));
    }

    fn sbc(self: *Cpu, m: u8) void {
        const borrow: i16 = 1 - @as(i16, self.p & C);
        const bin: i16 = @as(i16, self.a) - m - borrow;
        const r: u8 = @truncate(@as(u16, @bitCast(bin)));
        self.flag(V, ((self.a ^ m) & (self.a ^ r)) & 0x80 != 0);
        self.flag(C, bin >= 0);
        self.nz(r);
        if (self.p & D == 0 or self.nes != null) {
            self.a = r;
            return;
        }
        // The decimal mode: the flags are those of the binary result.
        var lo: i16 = @as(i16, self.a & 0x0f) - (m & 0x0f) - borrow;
        var hi: i16 = @as(i16, self.a >> 4) - (m >> 4);
        if (lo < 0) {
            lo -= 6;
            hi -= 1;
        }
        if (hi < 0) hi -= 6;
        self.a = @truncate(@as(u16, @bitCast((hi << 4) | (lo & 0x0f))));
    }

    /// The output of CHROUT, from PETSCII to ASCII. A RETURN is a new
    /// line; the codes of the screen editor are dropped.
    fn putByte(self: *Cpu, c: u8) void {
        const ch: ?u8 = switch (c) {
            13 => '\n',
            0x20...0x40, 0x5b, 0x5d => c,
            0x41...0x5a => c + 0x20,
            0xc1...0xda => c - 0x80,
            else => null,
        };
        if (ch) |b| self.out.append(self.gpa, b) catch {};
    }
};

fn testRun(code: []const u8) !Cpu {
    var c = try Cpu.init(std.testing.allocator);
    try c.load(0x1000, code);
    c.pc = 0x1000;
    _ = c.run(10_000);
    return c;
}

test "the simulator runs a loop and counts its cycles" {
    // LDX #5; loop: DEX; BNE loop; RTS
    var c = try testRun(&.{ 0xa2, 0x05, 0xca, 0xd0, 0xfd, 0x60 });
    defer c.deinit();
    try std.testing.expectEqual(@as(u8, 0), c.x);
    // 2 + 5 * (2 + 3) - 1 + 6
    try std.testing.expectEqual(@as(u64, 32), c.cycles);
}

test "the simulator: ADC flags, decimal mode, CHROUT" {
    // CLC; LDA #$7F; ADC #1 -> V and N; STA $10
    // SED; CLC; LDA #$19; ADC #$28 -> $47; CLD; STA $11
    // LDA #$48; JSR $FFD2; LDA #13; JSR $FFD2; RTS
    var c = try testRun(&.{
        0x18, 0xa9, 0x7f, 0x69, 0x01, 0x85, 0x10, 0x08, 0x68, 0x85, 0x12,
        0xf8, 0x18, 0xa9, 0x19, 0x69, 0x28, 0xd8, 0x85, 0x11, 0xa9, 0x48,
        0x20, 0xd2, 0xff, 0xa9, 0x0d, 0x20, 0xd2, 0xff, 0x60,
    });
    defer c.deinit();
    try std.testing.expectEqual(@as(u8, 0x80), c.mem[0x10]);
    try std.testing.expect(c.mem[0x12] & (V | N) == V | N);
    try std.testing.expectEqual(@as(u8, 0x47), c.mem[0x11]);
    try std.testing.expectEqualStrings("h\n", c.out.items);
}
