//! The NES target of the 6502 back end (docs/modules/nes.md): the code
//! at the reset vector, the handler of the NMI, and the bytes of the
//! `.nes` file.
//!
//! The reset code turns off the PPU, the interrupt of the frame counter
//! of the APU, and the IRQ of the DMC, sets the stack, and waits for two
//! vblanks while it clears the 2 KB of RAM. The shadow OAM at $0200 gets
//! $FF in each byte, so each sprite is below the screen. Then it turns on
//! the 4 channels of the APU and calls the start code of gen.zig. At the
//! end of the program the code writes $401E, which stops the simulator,
//! and loops.
//!
//! The NMI comes at the start of each vblank when bit 7 of $2000 is on.
//! The handler keeps A, X, and Y on the stack and uses only the bytes
//! $00 to $0F of the zero page:
//!
//! 1. It copies the shadow OAM at $0200 to the PPU with a DMA.
//! 2. When `ready` is not 0, it copies the update list at $0300 to the
//!    PPU and sets `ready` to 0. Each entry is the high byte and the low
//!    byte of a PPU address, a count N (bit 7 on: the address goes up by
//!    32 after each byte, for a column), and N bytes. A high byte of $80
//!    or more ends the list.
//! 3. It writes the shadows of $2000 (`ctrl`) and $2001 (`mask`) and the
//!    scroll (`sx`, `sy`). With `split` not 0, the top of the screen
//!    shows nametable 0 at scroll 0, and the handler waits for the hit of
//!    sprite 0, then writes the scroll and the nametable of `ctrl`.
//! 4. It reads the two controllers into `pad` and `pad2`: bit 7 is A,
//!    then B, Select, Start, Up, Down, Left, and bit 0 is Right.
//! 5. It adds 1 to `frame`.
//!
//! A UxROM cartridge (mapper 2) has 8 banks of 16 KB. The last bank is
//! fixed at $C000, and a write to the ROM selects the bank at $8000. The
//! code and the near data start at $8000 in bank 0 and go on in the
//! fixed bank; banks 1 to 6 hold the data of `ztcl::board::far`, and
//! bank 6 also holds the tiles, which the reset code copies to the CHR
//! RAM. The routines that change the bank are in the fixed area at
//! $FF00, outside the code: the reset and the NMI enter there and select
//! bank 0, `farpeek` selects a bank for 2 reads, and the end of the NMI
//! selects again the bank in `bank`. A write to the ROM must write the
//! byte that the ROM holds at that address (a bus conflict), so each
//! write goes to the table of the bank numbers at $FF00.
//!
//! The rules of the hardware come from the pages of the NESdev wiki on
//! the PPU registers, the PPU power-up state, the init code, OAM DMA, the
//! standard controller, the APU, and the iNES and NES 2.0 formats.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");

const Asm = enc.Asm;
const Label = enc.Label;

/// The bytes of the zero page of the handler.
pub const zp = struct {
    pub const frame = 0x00;
    pub const ready = 0x01;
    pub const pad = 0x02;
    pub const pad2 = 0x03;
    pub const ctrl = 0x04;
    pub const mask = 0x05;
    pub const sx = 0x06;
    pub const sy = 0x07;
    pub const split = 0x08;
    /// The bank at $8000 of a UxROM cartridge.
    pub const bank = 0x09;
};

/// The shadow OAM, and the update list of the PPU.
pub const oam: u16 = 0x0200;
pub const list: u16 = 0x0300;
pub const list_size = 128;

/// The ports of the simulator: a byte to the output, the end of the
/// program, and the end of the work of a frame. The hardware ignores
/// writes there.
pub const port_out: u16 = 0x401f;
pub const port_end: u16 = 0x401e;
pub const port_mark: u16 = 0x401d;

/// The address of the routine in place of CHROUT: STA $401F; RTS.
pub const chrout: u16 = 0xffd2;
pub const chrout_code = [_]u8{ 0x8d, 0x1f, 0x40, 0x60 };

/// The fixed area of a UxROM cartridge, from $FF00 to $FFD1: the table of
/// the bank numbers, then the routines.
pub const fixed: u16 = 0xff00;
/// The bank of the tiles of the CHR RAM.
pub const chr_bank = 6;
pub const Fixed = struct {
    reset: u16,
    nmi: u16,
    irq: u16,
    nmi_exit: u16,
    farpeek: u16,
    chr_copy: u16,
    code: [nes_fixed_len]u8,
};
const nes_fixed_len = 0xffd2 - 0xff00;

/// The bytes of the fixed area. `org` is the start of the code, `nmi` the
/// handler, and `t` and `acc` the bytes of the code generator.
pub fn fixedArea(gpa: std.mem.Allocator, org: u16, nmi: u16, t: u16, acc: u16) enc.Error!Fixed {
    var a: Asm = .init(gpa, fixed);
    defer a.deinit();
    for (0..8) |i| try a.byte(@intCast(i));
    var f: Fixed = undefined;
    // The reset: bank 0, then the code.
    f.reset = @intCast(a.here());
    try a.op0(.sei);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .abs, fixed);
    try a.op(.jmp, .abs, org);
    // The NMI: bank 0, then the handler.
    f.nmi = @intCast(a.here());
    try a.op0(.pha);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .abs, fixed);
    try a.op0(.pla);
    try a.op(.jmp, .abs, nmi);
    // The end of the NMI: the bank of `bank` again.
    f.nmi_exit = @intCast(a.here());
    try a.op0(.pha);
    try a.op0(.txa);
    try a.op0(.pha);
    try a.op(.ldx, .zp, zp.bank);
    try a.op0(.txa);
    try a.op(.sta, .absx, fixed);
    try a.op0(.pla);
    try a.op0(.tax);
    try a.op0(.pla);
    f.irq = @intCast(a.here());
    try a.op0(.rti);
    // farpeek: ACC = the 2 bytes at T in bank X. `bank` changes before
    // the bank, so an NMI between the two selects the right bank.
    f.farpeek = @intCast(a.here());
    try a.op(.stx, .zp, zp.bank);
    try a.op0(.txa);
    try a.op(.sta, .absx, fixed);
    try a.op(.ldy, .imm, 0);
    try a.op(.lda, .indy, t);
    try a.op(.sta, .zp, acc);
    try a.op0(.iny);
    try a.op(.lda, .indy, t);
    try a.op(.sta, .zp, acc + 1);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .zp, zp.bank);
    try a.op(.sta, .abs, fixed);
    try a.op0(.rts);
    // The copy of the 8 KB of tiles of bank 6 to the CHR RAM.
    f.chr_copy = @intCast(a.here());
    try a.op(.bit, .abs, 0x2002);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .abs, 0x2006);
    try a.op(.sta, .abs, 0x2006);
    try a.op(.sta, .zp, t);
    try a.op(.ldx, .imm, chr_bank);
    try a.op(.stx, .zp, zp.bank);
    try a.op0(.txa);
    try a.op(.sta, .absx, fixed);
    try a.op(.lda, .imm, 0x80);
    try a.op(.sta, .zp, t + 1);
    try a.op(.ldy, .imm, 0);
    try a.op(.ldx, .imm, 32);
    const copy = try a.newLabel();
    a.bind(copy);
    try a.op(.lda, .indy, t);
    try a.op(.sta, .abs, 0x2007);
    try a.op0(.iny);
    try a.branch(.bne, copy);
    try a.op(.inc, .zp, t + 1);
    try a.op0(.dex);
    try a.branch(.bne, copy);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .zp, zp.bank);
    try a.op(.sta, .abs, fixed);
    try a.op0(.rts);
    const code = try a.finish();
    std.debug.assert(code.len <= nes_fixed_len);
    f.code = @splat(0xff);
    @memcpy(f.code[0..code.len], code);
    return f;
}

/// The reset code: the setup of the machine, then a JSR to `body`. With
/// `chr_copy` not 0, it calls that routine of the fixed area after the
/// clear of the RAM, while the PPU is off.
pub fn reset(a: *Asm, body: Label, chr_copy: u16) enc.Error!void {
    try a.op0(.sei);
    try a.op0(.cld);
    try a.op(.ldx, .imm, 0x40);
    try a.op(.stx, .abs, 0x4017);
    try a.op(.ldx, .imm, 0xff);
    try a.op0(.txs);
    try a.op0(.inx);
    try a.op(.stx, .abs, 0x2000);
    try a.op(.stx, .abs, 0x2001);
    try a.op(.stx, .abs, 0x4010);
    try a.op(.bit, .abs, 0x2002);
    const v1 = try a.newLabel();
    a.bind(v1);
    try a.op(.bit, .abs, 0x2002);
    try a.branch(.bpl, v1);
    // Clear the RAM; the page of the OAM gets $FF.
    const clr = try a.newLabel();
    a.bind(clr);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .zpx, 0);
    inline for (.{ 0x100, 0x300, 0x400, 0x500, 0x600, 0x700 }) |p| try a.op(.sta, .absx, p);
    try a.op(.lda, .imm, 0xff);
    try a.op(.sta, .absx, oam);
    try a.op0(.inx);
    try a.branch(.bne, clr);
    const v2 = try a.newLabel();
    a.bind(v2);
    try a.op(.bit, .abs, 0x2002);
    try a.branch(.bpl, v2);
    if (chr_copy != 0) try a.op(.jsr, .abs, chr_copy);
    try a.op(.lda, .imm, 0x0f);
    try a.op(.sta, .abs, 0x4015);
    try a.jsr(body);
    const end = try a.newLabel();
    a.bind(end);
    try a.op(.sta, .abs, port_end);
    try a.jmp(end);
}

pub const Handlers = struct { nmi: Label, irq: Label };

/// The handlers of the NMI and of the IRQ.
pub fn handlers(a: *Asm, nmi_exit: u16) enc.Error!Handlers {
    const nmi = try a.newLabel();
    const irq = try a.newLabel();
    a.bind(nmi);
    try a.op0(.pha);
    try a.op0(.txa);
    try a.op0(.pha);
    try a.op0(.tya);
    try a.op0(.pha);
    try a.op(.bit, .abs, 0x2002);
    // 1. The OAM.
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .abs, 0x2003);
    try a.op(.lda, .imm, oam >> 8);
    try a.op(.sta, .abs, 0x4014);
    // 2. The update list.
    const no_list = try a.newLabel();
    const next = try a.newLabel();
    const done = try a.newLabel();
    const copy = try a.newLabel();
    try a.op(.lda, .zp, zp.ready);
    try a.branch(.beq, no_list);
    try a.op(.ldx, .imm, 0);
    a.bind(next);
    try a.op(.lda, .absx, list);
    try a.branch(.bmi, done);
    try a.op(.sta, .abs, 0x2006);
    try a.op(.lda, .absx, list + 1);
    try a.op(.sta, .abs, 0x2006);
    // Bit 7 of the count goes to bit 2 of $2000: a step of 32.
    try a.op(.lda, .absx, list + 2);
    try a.op(.@"and", .imm, 0x80);
    inline for (0..5) |_| try a.op0(.lsr);
    try a.op(.ora, .zp, zp.ctrl);
    try a.op(.sta, .abs, 0x2000);
    try a.op(.lda, .absx, list + 2);
    try a.op(.@"and", .imm, 0x7f);
    try a.op0(.tay);
    try a.op0(.inx);
    try a.op0(.inx);
    try a.op0(.inx);
    try a.op0(.tya);
    try a.branch(.beq, next);
    a.bind(copy);
    try a.op(.lda, .absx, list);
    try a.op(.sta, .abs, 0x2007);
    try a.op0(.inx);
    try a.op0(.dey);
    try a.branch(.bne, copy);
    try a.jmp(next);
    a.bind(done);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .zp, zp.ready);
    a.bind(no_list);
    // 3. The control, the scroll, and the mask.
    const whole = try a.newLabel();
    const scrolled = try a.newLabel();
    try a.op(.lda, .zp, zp.split);
    try a.branch(.beq, whole);
    try a.op(.lda, .zp, zp.ctrl);
    try a.op(.@"and", .imm, 0xfc);
    try a.op(.sta, .abs, 0x2000);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .abs, 0x2005);
    try a.op(.sta, .abs, 0x2005);
    try a.jmp(scrolled);
    a.bind(whole);
    try a.op(.lda, .zp, zp.ctrl);
    try a.op(.sta, .abs, 0x2000);
    try a.op(.lda, .zp, zp.sx);
    try a.op(.sta, .abs, 0x2005);
    try a.op(.lda, .zp, zp.sy);
    try a.op(.sta, .abs, 0x2005);
    a.bind(scrolled);
    try a.op(.lda, .zp, zp.mask);
    try a.op(.sta, .abs, 0x2001);
    // 4. The controllers: a strobe, then 8 reads of each port.
    try a.op(.lda, .imm, 1);
    try a.op(.sta, .abs, 0x4016);
    try a.op(.lda, .imm, 0);
    try a.op(.sta, .abs, 0x4016);
    try a.op(.ldx, .imm, 8);
    const rd = try a.newLabel();
    a.bind(rd);
    try a.op(.lda, .abs, 0x4016);
    try a.op0(.lsr);
    try a.op(.rol, .zp, zp.pad);
    try a.op(.lda, .abs, 0x4017);
    try a.op0(.lsr);
    try a.op(.rol, .zp, zp.pad2);
    try a.op0(.dex);
    try a.branch(.bne, rd);
    // 5. The frame.
    try a.op(.inc, .zp, zp.frame);
    // The split: wait for the end of the vblank, which clears the hit
    // of sprite 0, then for the hit.
    const out = try a.newLabel();
    try a.op(.lda, .zp, zp.split);
    try a.branch(.beq, out);
    const w1 = try a.newLabel();
    a.bind(w1);
    try a.op(.bit, .abs, 0x2002);
    try a.branch(.bvs, w1);
    const w2 = try a.newLabel();
    a.bind(w2);
    try a.op(.bit, .abs, 0x2002);
    try a.branch(.bvc, w2);
    try a.op(.lda, .zp, zp.ctrl);
    try a.op(.sta, .abs, 0x2000);
    try a.op(.lda, .zp, zp.sx);
    try a.op(.sta, .abs, 0x2005);
    try a.op(.lda, .zp, zp.sy);
    try a.op(.sta, .abs, 0x2005);
    a.bind(out);
    try a.op0(.pla);
    try a.op0(.tay);
    try a.op0(.pla);
    try a.op0(.tax);
    try a.op0(.pla);
    // A UxROM cartridge ends the NMI in the fixed area, which selects the
    // bank of before.
    if (nmi_exit != 0) try a.op(.jmp, .abs, nmi_exit);
    a.bind(irq);
    try a.op0(.rti);
    return .{ .nmi = nmi, .irq = irq };
}

/// The `.nes` file: a header of NES 2.0, the PRG ROM, and the CHR ROM.
/// With no CHR ROM, the cartridge has 8 KB of CHR RAM. The nametables
/// have vertical mirroring, for a scroll from side to side; the timing
/// is NTSC, and the input is the standard controller.
pub fn file(a: std.mem.Allocator, prg: []const u8, chr: []const u8, mapper: u8) ![]u8 {
    std.debug.assert(prg.len % 0x4000 == 0 and chr.len % 0x2000 == 0);
    const out = try a.alloc(u8, 16 + prg.len + chr.len);
    @memset(out[0..16], 0);
    @memcpy(out[0..4], "NES\x1a");
    out[4] = @intCast(prg.len / 0x4000);
    out[5] = @intCast(chr.len / 0x2000);
    out[6] = ((mapper & 0x0f) << 4) | 0x01;
    out[7] = (mapper & 0xf0) | 0x08;
    // Byte 11: the CHR RAM, 64 << 7 = 8 KB.
    if (chr.len == 0) out[11] = 0x07;
    out[15] = 0x01;
    @memcpy(out[16..][0..prg.len], prg);
    @memcpy(out[16 + prg.len ..], chr);
    return out;
}

test "the header of a .nes file" {
    const prg = @as([0x8000]u8, @splat(0));
    const chr = @as([0x2000]u8, @splat(0));
    const f = try file(std.testing.allocator, &prg, &chr, 3);
    defer std.testing.allocator.free(f);
    try std.testing.expectEqualSlices(u8, &.{ 'N', 'E', 'S', 0x1a, 2, 1, 0x31, 0x08 }, f[0..8]);
    try std.testing.expectEqual(@as(usize, 16 + 0xa000), f.len);
}
