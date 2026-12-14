//! A model of the text mode of the ST7920, the controller of the 128x64
//! display of the CR-10 V3, on its 3-wire serial bus, for the simulator.
//!
//! The simulator calls `edge` with the levels of the port before and
//! after each write. With CS high, each rising edge of SCLK shifts in the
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
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const St7920 = struct {
    /// The data address of the port, and the bit of each line.
    port: u16,
    cs: u3,
    sid: u3,
    sclk: u3,
    text: [4][16]u8 = @splat(@splat(' ')),
    /// The character address: 0 to 63.
    ac: u8 = 0,
    on: bool = false,
    frame: u32 = 0,
    bits: u8 = 0,
    /// The frames with a bad sync byte, and the commands that the model
    /// does not know.
    bad: u32 = 0,
    /// The characters and commands that the display took.
    frames: u32 = 0,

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

    fn command(s: *St7920, v: u8) void {
        if (v & 0x80 != 0) {
            s.ac = (v & 0x1f) * 2;
        } else if (v == 0x01) {
            s.text = @splat(@splat(' '));
            s.ac = 0;
        } else if (v & 0xfe == 0x02) {
            s.ac = 0;
        } else if (v & 0xf8 == 0x08) {
            s.on = v & 4 != 0;
        } else if (v & 0xfc == 0x04 or v & 0xe0 == 0x20) {
            // The entry mode and the function set: the model keeps the
            // defaults of the basic set.
        } else s.bad += 1;
    }

    /// The 4 lines, with their spaces at the end.
    pub fn lines(s: *const St7920) [4][16]u8 {
        return s.text;
    }
};

test "a frame of text and an address" {
    var s: St7920 = .{ .port = 0x22, .cs = 5, .sid = 7, .sclk = 3 };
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
