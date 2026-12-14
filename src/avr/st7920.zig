//! A model of the text mode of the ST7920, the controller of the 128x64
//! display of the CR-10 V3, on its 3-wire serial bus, for the simulator.
//!
//! The simulator calls `write` with each write to an I/O register. The
//! three lines can be on three ports: `write` keeps their levels as the
//! bits 0 (CS), 1 (SID), and 2 (SCLK) of one byte, and calls `edge` with
//! that byte before and after. With CS high, each rising edge of SCLK shifts in the
//! level of SID, most significant bit first. A frame is 24 bits: the
//! sync byte 11111 RW RS 0, then the high nibble of the value in the top
//! of a byte, then the low nibble in the top of a byte. CS low ends a
//! frame. RS 0 is a command, RS 1 a character.
//!
//! The text mode has 4 lines of 16 half-width characters. The address
//! counter counts characters: the command 0x80 | A sets it to the word
//! A, two characters, and each character moves it on by one. The words
//! 0x00 to 0x07 are line 0, 0x10 to 0x17 line 1, 0x08 to 0x0f line 2,
//! and 0x18 to 0x1f line 3, so line 0 runs on into line 2, as on the
//! chip. A frame that the model does not know counts in `bad`.
//!
//! The extended set (function set 0x34, with bit 1 for the graphics
//! on) has the graphics RAM: 64 rows of 128 pixels, a byte for 8 pixels
//! with the left one in the top bit. Two 0x80 commands set its address,
//! the row first (0 to 31), then the word across (0 to 15); the words
//! 8 to 15 hold the rows 32 to 63. Each data byte moves on by a byte.
//! The function set 0x30 goes back to the basic set, and the graphics
//! stay on.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Line = struct { port: u16, bit: u3 };

pub const St7920 = struct {
    /// The bit of each line in the levels that `edge` takes.
    cs: u3 = 0,
    sid: u3 = 1,
    sclk: u3 = 2,
    /// The port and the bit of CS, SID, and SCLK on the chip.
    wires: [3]Line = undefined,
    level: u8 = 0,
    text: [4][16]u8 = @splat(@splat(' ')),
    /// The character address: 0 to 63.
    ac: u8 = 0,
    on: bool = false,
    /// The extended set, the graphics on, and the address of the
    /// graphics RAM.
    re: bool = false,
    graphics: bool = false,
    gv: u8 = 0,
    gh: u8 = 0,
    g_second: bool = false,
    g_low: bool = false,
    gdram: [64][16]u8 = @splat(@splat(0)),
    frame: u32 = 0,
    bits: u8 = 0,
    /// The frames with a bad sync byte, and the commands that the model
    /// does not know.
    bad: u32 = 0,
    /// The characters and commands that the display took.
    frames: u32 = 0,

    /// A write of `v` to the I/O register at data address `addr`.
    pub fn write(s: *St7920, addr: u16, v: u8) void {
        var lvl = s.level;
        for (s.wires, 0..) |w, i| if (w.port == addr) {
            const m = @as(u8, 1) << @intCast(i);
            lvl = if ((v >> w.bit) & 1 != 0) lvl | m else lvl & ~m;
        };
        if (lvl == s.level) return;
        const old = s.level;
        s.level = lvl;
        s.edge(old, lvl);
    }

    pub fn edge(s: *St7920, old: u8, new: u8) void {
        const bit = struct {
            fn at(v: u8, b: u3) bool {
                return (v >> b) & 1 != 0;
            }
        }.at;
        if (!bit(new, s.cs)) {
            s.bits = 0;
            s.frame = 0;
            return;
        }
        if (bit(old, s.sclk) or !bit(new, s.sclk)) return;
        s.frame = (s.frame << 1) | @intFromBool(bit(new, s.sid));
        s.bits += 1;
        if (s.bits < 24) return;
        s.bits = 0;
        const sync: u8 = @truncate(s.frame >> 16);
        const hi: u8 = @truncate(s.frame >> 8);
        const lo: u8 = @truncate(s.frame);
        s.frame = 0;
        if (sync & 0xf9 != 0xf8 or hi & 0x0f != 0 or lo & 0x0f != 0) {
            s.bad += 1;
            return;
        }
        s.frames += 1;
        const v = hi | (lo >> 4);
        if (sync & 2 != 0) s.put(v) else s.command(v);
    }

    fn put(s: *St7920, c: u8) void {
        if (s.re) {
            const row = (s.gv & 31) + @as(usize, if (s.gh >= 8) 32 else 0);
            s.gdram[row][(s.gh & 7) * 2 + @intFromBool(s.g_low)] = c;
            s.g_low = !s.g_low;
            if (!s.g_low) s.gh = (s.gh + 1) & 15;
            return;
        }
        const word = s.ac / 2;
        const row: usize = switch (word) {
            0x00...0x07 => 0,
            0x10...0x17 => 1,
            0x08...0x0f => 2,
            else => 3,
        };
        const col: usize = (word & 7) * 2 + s.ac % 2;
        s.text[row][col] = c;
        s.ac = (s.ac + 1) % 64;
    }

    /// A command byte, in the set that the last function set chose.
    fn command(s: *St7920, v: u8) void {
        // 001DxRGx, the function set, in both sets: RE (bit 2) picks the
        // extended set, and G (bit 1) turns the graphics on, only with
        // RE = 1; with RE = 0 the graphics stay as they are.
        if (v & 0xe0 == 0x20) {
            s.re = v & 4 != 0;
            if (s.re) s.graphics = v & 2 != 0;
            return;
        }
        // The extended set (RE = 1). The model knows one command of it:
        // 1xxxxxxx, the address of the graphics RAM, which comes as two
        // commands in a row: the row first (0 to 63 in the low 6 bits;
        // the chip uses 0 to 31), then the word across (0 to 15 in the
        // low 4 bits). The second resets the byte within the word.
        if (s.re) {
            if (v & 0x80 == 0) {
                // Standby, scroll, reverse, and the scroll address: not
                // in the model.
                s.bad += 1;
            } else if (!s.g_second) {
                s.gv = v & 0x3f;
                s.g_second = true;
            } else {
                s.gh = v & 0x0f;
                s.g_low = false;
                s.g_second = false;
            }
            return;
        }
        // The basic set (RE = 0), by the highest bit that is set, as in
        // the table of instructions of the data sheet of the ST7920.
        if (v & 0x80 != 0) {
            // 1xxxxxxx, the address of the text RAM: the low 5 bits are
            // a word of 2 characters, so the address counter counts
            // characters from 2 * word.
            s.ac = (v & 0x1f) * 2;
        } else if (v == 0x01) {
            // 00000001, clear: spaces in the text RAM, and the address 0.
            s.text = @splat(@splat(' '));
            s.ac = 0;
        } else if (v & 0xfe == 0x02) {
            // 0000001x, home: the address 0, with the text kept.
            s.ac = 0;
        } else if (v & 0xf8 == 0x08) {
            // 00001DCB, the display on (D), the cursor (C), and its blink
            // (B): the model keeps only D.
            s.on = v & 4 != 0;
        } else if (v & 0xfc == 0x04) {
            // 000001IS, the entry mode: the model keeps the default, the
            // address up by 1 after each character with no shift, which
            // the runtime sets with 0x06.
        } else s.bad += 1;
    }

    /// The pixel at x, y of the graphics RAM.
    pub fn pixel(s: *const St7920, x: usize, y: usize) bool {
        return (s.gdram[y][x / 8] >> @intCast(7 - x % 8)) & 1 != 0;
    }

    /// The 4 lines, with their spaces at the end.
    pub fn lines(s: *const St7920) [4][16]u8 {
        return s.text;
    }
};

test "a frame of text and an address" {
    var s: St7920 = .{ .cs = 5, .sid = 7, .sclk = 3 };
    const send = struct {
        fn byte(m: *St7920, lvl: *u8, b: u8) void {
            var i: u4 = 0;
            while (i < 8) : (i += 1) {
                const sid: u8 = if ((b << @intCast(i)) & 0x80 != 0) 1 << 7 else 0;
                var v = (lvl.* & ~@as(u8, 1 << 7)) | sid;
                m.edge(lvl.*, v);
                lvl.* = v;
                v |= 1 << 3;
                m.edge(lvl.*, v);
                lvl.* = v;
                v &= ~@as(u8, 1 << 3);
                m.edge(lvl.*, v);
                lvl.* = v;
            }
        }
        fn frame(m: *St7920, sync: u8, v: u8) void {
            var lvl: u8 = 1 << 5;
            m.edge(0, lvl);
            byte(m, &lvl, sync);
            byte(m, &lvl, v & 0xf0);
            byte(m, &lvl, v << 4);
            m.edge(lvl, 0);
        }
    };
    send.frame(&s, 0xf8, 0x0c);
    send.frame(&s, 0xf8, 0x90 | 1);
    send.frame(&s, 0xfa, 'h');
    send.frame(&s, 0xfa, 'i');
    try std.testing.expect(s.on);
    try std.testing.expectEqualStrings("  hi            ", &s.text[1]);
    try std.testing.expectEqual(@as(u32, 0), s.bad);
}
