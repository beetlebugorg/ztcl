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
    .zp_hi = 0x73,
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

pub const all = [_]*const Board{ &c64, &c128 };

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
