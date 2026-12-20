//! The machines of the 6502 back end (docs/dev/6502-plan.md): the memory
//! map of each machine that a compiled program uses.
//!
//! A program is a `.prg` file: the load address, then a BASIC line
//! `10 SYS N` and the code at N, so the program starts with RUN. The
//! code, its data, and its static RAM sit between the start of BASIC and
//! the end of the free RAM; the software stack grows down from that end.
//! The zero page bytes of the program are bytes that BASIC uses only for
//! its temporary values, and the KERNAL does not touch, so the program
//! returns to BASIC at its end.
//!
//! An NES board is a cartridge: the code and its data are in the PRG ROM
//! from $8000, with the vectors at $FFFA. The static RAM and the software
//! stack are in the 2 KB of RAM, from $0380 to $07FF; the zero page from
//! $26 holds the globals with the most uses. nes.zig has the start, the
//! handler of the NMI, and the bytes of the `.nes` file.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Zp = struct {
    /// The value of an expression, and the second operand.
    acc: u8,
    b: u8,
    /// The software stack pointer and the frame pointer.
    sp: u8,
    fp: u8,
    /// A pointer, and 4 bytes of scratch.
    t: u8,
    w: u8,
};

pub const Board = struct {
    name: []const u8,
    what: []const u8,
    /// The load address of the `.prg`: the start of BASIC.
    load: u16,
    /// The end of the RAM for the program and its stack (one past).
    ram_end: u16,
    /// The clock of the 6502 in Hz.
    hz: u32,
    zp: Zp,
    /// The base of the SID.
    sid: u16 = 0xd400,
    /// The memory that `ztcl::board::data` fills at the load, from
    /// `data_lo` to `data_hi` (one past), above the stack. 0 and 0 for
    /// none. Data can also go in the RAM of the program above the
    /// image: then the stack starts below the lowest such data.
    data_lo: u16 = 0,
    data_hi: u16 = 0,
    /// The value of the port at $01 while the program runs, and at its
    /// end; 0 and 0 to keep the port as it is.
    port_run: u8 = 0,
    port_end: u8 = 0,
    /// Bytes of the zero page, from `zp_lo` to `zp_hi` (one past), for
    /// the globals with the most uses. The start keeps their old values
    /// and the end puts them back. 0 and 0 for none.
    zp_lo: u8 = 0,
    zp_hi: u8 = 0,
    /// An NES cartridge: the iNES mapper (0 is NROM, 3 is CNROM), the
    /// size of its CHR ROM, and the start of the static RAM. A board with
    /// no `nes` loads into RAM with a BASIC line, and its static RAM
    /// follows the image.
    nes: bool = false,
    mapper: u8 = 0,
    chr_size: u32 = 0,
    /// The banks of 16 KB of PRG ROM: 2 for NROM and CNROM. With more, a
    /// UxROM cartridge with CHR RAM.
    prg_banks: u8 = 2,
    ram_lo: u16 = 0,

    /// The 2 bytes of the zero page that hold the line for a stop, or 0
    /// for 2 bytes of the static RAM. They are outside `zp_lo` to
    /// `zp_hi`, which a stop puts back before it prints the line.
    zp_line: u8 = 0,
    /// Free RAM below the load address, from `low_lo` to `low_hi` (one
    /// past), for the arrays when they fit: the image does not hold
    /// them, and the start clears them. 0 and 0 for none.
    low_lo: u16 = 0,
    low_hi: u16 = 0,

    /// The address of the first byte of code: after the BASIC line, or
    /// the start of the ROM.
    pub fn org(b: *const Board) u16 {
        return if (b.nes) b.load else b.load + 12;
    }
};

/// The free bytes of the zero page: $FB to $FE, and the temporary bytes
/// of BASIC from $22.
const zp_cbm: Zp = .{ .acc = 0xfb, .b = 0xfd, .sp = 0x22, .fp = 0x24, .t = 0x26, .w = 0x28 };

/// The C64 (PAL): BASIC at $0801. The program turns the BASIC ROM at
/// $A000 off while it runs ($01 = $36), so its RAM goes to $BFFF, and
/// turns it on at the end. The KERNAL stays on.
pub const c64: Board = .{
    .name = "c64",
    .what = "Commodore 64 (PAL)",
    .load = 0x0801,
    .ram_end = 0xc000,
    .hz = 985_248,
    .zp = zp_cbm,
    // $C000 to $CFFF; the I/O at $D000 stops the range.
    .data_lo = 0xc000,
    .data_hi = 0xd000,
    .port_run = 0x36,
    .port_end = 0x37,
    // The temporary bytes and the float accumulators of BASIC, which
    // BASIC does not use while its ROM is off.
    .zp_lo = 0x39,
    .zp_hi = 0x71,
    // A temporary pointer of BASIC: the start does not save it, so a
    // stop still has its line after it puts the other bytes back.
    .zp_line = 0x71,
    // The buffer of the tape and the screen at $0400, which the KERNAL
    // writes only at the end of the program.
    .low_lo = 0x0334,
    .low_hi = 0x0800,
};

/// The C128 in its C128 mode, bank 15: BASIC at $1C01, the BASIC ROM at
/// $4000.
pub const c128: Board = .{
    .name = "c128",
    .what = "Commodore 128 (PAL), 40 columns at 1 MHz",
    .load = 0x1c01,
    .ram_end = 0x4000,
    .hz = 985_248,
    .zp = zp_cbm,
};

/// The bytes of the zero page of an NES program: $00 to $0F for the
/// handler of the NMI (nes.zig), then the bytes of the code generator.
const zp_nes: Zp = .{ .acc = 0x10, .b = 0x12, .sp = 0x14, .fp = 0x16, .t = 0x18, .w = 0x1e };

/// The NES (NTSC) with an NROM-256 cartridge: 32 KB of PRG ROM at $8000
/// and 8 KB of CHR ROM. The data of `ztcl::board::data` goes in the ROM,
/// below $FFD2.
pub const nes: Board = .{
    .name = "nes",
    .what = "NES (NTSC), NROM-256: 32 KB PRG, 8 KB CHR",
    .load = 0x8000,
    .ram_end = 0x0800,
    .hz = 1_789_773,
    .zp = zp_nes,
    .data_lo = 0x8000,
    .data_hi = 0xffd2,
    .zp_lo = 0x26,
    .zp_hi = 0xfe,
    .nes = true,
    .mapper = 0,
    .chr_size = 0x2000,
    .ram_lo = 0x0380,
};

/// The NES with a CNROM cartridge: 32 KB of PRG ROM and 4 banks of 8 KB
/// of CHR ROM. A write of N to the ROM selects bank N; the byte at that
/// address must be N, for the bus conflict.
pub const nes_cnrom: Board = blk: {
    var b = nes;
    b.name = "nes-cnrom";
    b.what = "NES (NTSC), CNROM: 32 KB PRG, 32 KB CHR in 4 banks";
    b.mapper = 3;
    b.chr_size = 0x8000;
    break :blk b;
};

/// The NES with a UxROM cartridge: 128 KB of PRG ROM in 8 banks of
/// 16 KB, and 8 KB of CHR RAM. The code and the near data are in bank 0
/// and the fixed bank 7, from $8000 to $FEFF; `ztcl::board::far` puts
/// data in banks 1 to 6, and `ztcl::board::farpeek` reads it. The tiles
/// of `ztcl::board::chr` go in bank 6, and the start copies them to the
/// CHR RAM.
pub const nes_uxrom: Board = blk: {
    var b = nes;
    b.name = "nes-uxrom";
    b.what = "NES (NTSC), UxROM: 128 KB PRG in 8 banks, 8 KB CHR RAM";
    b.mapper = 2;
    b.data_hi = 0xff00;
    b.prg_banks = 8;
    break :blk b;
};

pub const all = [_]*const Board{ &c64, &c128, &nes, &nes_cnrom, &nes_uxrom };

pub fn find(name: []const u8) ?*const Board {
    for (all) |b| if (std.mem.eql(u8, b.name, name)) return b;
    return null;
}

/// The bytes of the BASIC line `10 SYS N` at `load`, with N the address
/// after the line: 12 bytes, so N is `load + 12`.
pub fn stub(load: u16) [12]u8 {
    const sys = load + 12;
    var digits: [4]u8 = undefined;
    _ = std.fmt.bufPrint(&digits, "{d:0>4}", .{sys}) catch unreachable;
    const next = load + 10;
    return .{
        @truncate(next), @intCast(next >> 8), 10,        0,         0x9e,
        digits[0],       digits[1],           digits[2], digits[3], 0,
        0,               0,
    };
}

test "the BASIC line of the C64 and the C128" {
    const s = stub(0x0801);
    try std.testing.expectEqualSlices(u8, &.{ 0x0b, 0x08, 10, 0, 0x9e, '2', '0', '6', '1', 0, 0, 0 }, &s);
    const t = stub(0x1c01);
    try std.testing.expectEqualSlices(u8, "7181", t[5..9]);
}
