//! A disassembler for the forms of `enc.zig`, for the listings of
//! `ztcl avr build -list` and the tests.
//!
//! For each form, `decode` reads the operand fields of the word by the
//! kind of the form, encodes the operands again with `enc.encode`, and
//! takes the first form that gives the same words. So the assembler is
//! the table of the decoder. A word that no form gives shows as `.word`.
//! The forms of `enc.zig` do not overlap, so the order of the search
//! changes no result.
//!
//! `format` writes the text in the syntax of the GNU and LLVM assemblers
//! for AVR, with decimal operands. A relative branch shows its target as
//! `.+N` or `.-N` in bytes, and `jmp` and `call` show the byte address.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const Form = enc.Form;
const Ops = enc.Ops;

pub const Inst = struct { f: Form, o: Ops, n: u2 };

fn sx(v: u16, bits: u4) i32 {
    const shift: u5 = @intCast(16 - @as(u5, bits));
    const x: i16 = @bitCast(v << @intCast(shift));
    return @as(i32, x >> @intCast(shift));
}

/// The operands of `w` in the fields of the kind of `f`, before the check.
fn fields(f: Form, w0: u16, w1: u16) Ops {
    return switch (enc.info(f).kind) {
        .rr => .{ .a = @intCast((w0 >> 4) & 0x1f), .b = @intCast(((w0 >> 5) & 0x10) | (w0 & 0x0f)) },
        .rk => .{ .a = @intCast(16 + ((w0 >> 4) & 0x0f)), .k = ((w0 >> 4) & 0xf0) | (w0 & 0x0f) },
        .rd => .{ .a = @intCast((w0 >> 4) & 0x1f) },
        .movw => .{ .a = @intCast(((w0 >> 4) & 0x0f) * 2), .b = @intCast((w0 & 0x0f) * 2) },
        .muls => .{ .a = @intCast(16 + ((w0 >> 4) & 0x0f)), .b = @intCast(16 + (w0 & 0x0f)) },
        .mul3 => .{ .a = @intCast(16 + ((w0 >> 4) & 0x07)), .b = @intCast(16 + (w0 & 0x07)) },
        .adiw => .{ .a = @intCast(24 + ((w0 >> 4) & 0x03) * 2), .k = ((w0 >> 2) & 0x30) | (w0 & 0x0f) },
        .disp => .{ .a = @intCast((w0 >> 4) & 0x1f), .k = ((w0 >> 8) & 0x20) | ((w0 >> 7) & 0x18) | (w0 & 0x07) },
        .abs16 => .{ .a = @intCast((w0 >> 4) & 0x1f), .k = w1 },
        .io => .{ .a = @intCast((w0 >> 4) & 0x1f), .k = ((w0 >> 5) & 0x30) | (w0 & 0x0f) },
        .io_bit => .{ .k = (w0 >> 3) & 0x1f, .b = @intCast(w0 & 0x07) },
        .reg_bit => .{ .a = @intCast((w0 >> 4) & 0x1f), .b = @intCast(w0 & 0x07) },
        .sreg => .{ .b = @intCast((w0 >> 4) & 0x07) },
        .none => .{},
        .abs22 => .{ .k = @intCast((@as(u32, (w0 >> 4) & 0x1f) << 17) | (@as(u32, w0 & 1) << 16) | w1) },
        .rel12 => .{ .k = sx(w0 & 0x0fff, 12) },
        .rel7 => .{ .b = @intCast(w0 & 0x07), .k = sx((w0 >> 3) & 0x7f, 7) },
    };
}

/// Decodes the instruction at the start of `ws`, or null for a word that
/// no form gives.
pub fn decode(ws: []const u16) ?Inst {
    if (ws.len == 0) return null;
    const w0 = ws[0];
    const w1: u16 = if (ws.len > 1) ws[1] else 0;
    for (std.enums.values(Form)) |f| {
        const o = fields(f, w0, w1);
        const w = enc.encode(f, o) catch continue;
        if (w.w[0] != w0) continue;
        if (w.n == 2 and (ws.len < 2 or w.w[1] != w1)) continue;
        return .{ .f = f, .o = o, .n = w.n };
    }
    return null;
}

fn mnemonic(f: Form) []const u8 {
    return switch (f) {
        .lpm_z, .lpm_zp => "lpm",
        .elpm_z, .elpm_zp => "elpm",
        .ld_x, .ld_xp, .ld_mx, .ld_yp, .ld_my, .ld_zp, .ld_mz => "ld",
        .st_x, .st_xp, .st_mx, .st_yp, .st_my, .st_zp, .st_mz => "st",
        .ldd_y, .ldd_z => "ldd",
        .std_y, .std_z => "std",
        else => @tagName(f),
    };
}

fn pointer(f: Form) []const u8 {
    return switch (f) {
        .lpm_z, .elpm_z => "Z",
        .lpm_zp, .elpm_zp, .ld_zp, .st_zp => "Z+",
        .ld_mz, .st_mz => "-Z",
        .ld_x, .st_x => "X",
        .ld_xp, .st_xp => "X+",
        .ld_mx, .st_mx => "-X",
        .ld_yp, .st_yp => "Y+",
        .ld_my, .st_my => "-Y",
        else => "",
    };
}

fn rel(w: *std.Io.Writer, words: i32) std.Io.Writer.Error!void {
    const b = words * 2;
    if (b < 0) try w.print(".{d}", .{b}) else try w.print(".+{d}", .{b});
}

/// Writes the text of one instruction.
pub fn format(w: *std.Io.Writer, i: Inst) std.Io.Writer.Error!void {
    const o = i.o;
    try w.writeAll(mnemonic(i.f));
    switch (enc.info(i.f).kind) {
        .rr, .muls, .mul3, .movw => try w.print(" r{d}, r{d}", .{ o.a, o.b }),
        .rk, .adiw => try w.print(" r{d}, {d}", .{ o.a, o.k }),
        .rd => switch (i.f) {
            .st_x, .st_xp, .st_mx, .st_yp, .st_my, .st_zp, .st_mz => try w.print(" {s}, r{d}", .{ pointer(i.f), o.a }),
            .lpm_z, .lpm_zp, .elpm_z, .elpm_zp, .ld_x, .ld_xp, .ld_mx, .ld_yp, .ld_my, .ld_zp, .ld_mz => try w.print(" r{d}, {s}", .{ o.a, pointer(i.f) }),
            else => try w.print(" r{d}", .{o.a}),
        },
        .disp => switch (i.f) {
            .ldd_y => try w.print(" r{d}, Y+{d}", .{ o.a, o.k }),
            .ldd_z => try w.print(" r{d}, Z+{d}", .{ o.a, o.k }),
            .std_y => try w.print(" Y+{d}, r{d}", .{ o.k, o.a }),
            else => try w.print(" Z+{d}, r{d}", .{ o.k, o.a }),
        },
        .abs16 => if (i.f == .sts) try w.print(" {d}, r{d}", .{ o.k, o.a }) else try w.print(" r{d}, {d}", .{ o.a, o.k }),
        .io => if (i.f == .out) try w.print(" {d}, r{d}", .{ o.k, o.a }) else try w.print(" r{d}, {d}", .{ o.a, o.k }),
        .io_bit => try w.print(" {d}, {d}", .{ o.k, o.b }),
        .reg_bit => try w.print(" r{d}, {d}", .{ o.a, o.b }),
        .sreg => try w.print(" {d}", .{o.b}),
        .none => {},
        .abs22 => try w.print(" {d}", .{o.k * 2}),
        .rel12 => {
            try w.writeAll(" ");
            try rel(w, o.k);
        },
        .rel7 => {
            try w.print(" {d}, ", .{o.b});
            try rel(w, o.k);
        },
    }
}

/// Writes a listing of `ws`, one line for each instruction, with the
/// byte address of `origin` (a word address) and the words in hex.
pub fn list(w: *std.Io.Writer, ws: []const u16, origin: u32) std.Io.Writer.Error!void {
    var at: usize = 0;
    while (at < ws.len) {
        const addr = (origin + @as(u32, @intCast(at))) * 2;
        if (decode(ws[at..])) |i| {
            if (i.n == 2) {
                try w.print("{x:0>6}: {x:0>4} {x:0>4}  ", .{ addr, ws[at], ws[at + 1] });
            } else try w.print("{x:0>6}: {x:0>4}       ", .{ addr, ws[at] });
            try format(w, i);
            try w.writeAll("\n");
            at += i.n;
        } else {
            try w.print("{x:0>6}: {x:0>4}       .word 0x{x:0>4}\n", .{ addr, ws[at], ws[at] });
            at += 1;
        }
    }
}

test "each row of the golden table decodes to its form" {
    const golden = @import("enc_golden.zig");
    for (golden.rows) |row| {
        var ws: [2]u16 = undefined;
        const n = row.bytes.len / 2;
        for (0..n) |j| ws[j] = std.mem.readInt(u16, row.bytes[j * 2 ..][0..2], .little);
        const i = decode(ws[0..n]) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(row.f, i.f);
        const again = try enc.encode(i.f, i.o);
        try std.testing.expectEqualSlices(u16, ws[0..n], again.slice());
    }
}

test "each 16-bit word decodes to a form that encodes it, or to none" {
    var count: u32 = 0;
    var w: u32 = 0;
    while (w <= 0xffff) : (w += 1) {
        const ws = [2]u16{ @intCast(w), 0x1234 };
        const i = decode(&ws) orelse continue;
        const again = try enc.encode(i.f, i.o);
        try std.testing.expectEqualSlices(u16, ws[0..i.n], again.slice());
        count += 1;
    }
    // Most of the space is defined.
    try std.testing.expect(count > 60000);
}

test "format" {
    var buf: [64]u8 = undefined;
    const cases = [_]struct { f: Form, o: Ops, s: []const u8 }{
        .{ .f = .ldi, .o = .{ .a = 16, .k = 171 }, .s = "ldi r16, 171" },
        .{ .f = .st_xp, .o = .{ .a = 5 }, .s = "st X+, r5" },
        .{ .f = .ldd_y, .o = .{ .a = 3, .k = 5 }, .s = "ldd r3, Y+5" },
        .{ .f = .out, .o = .{ .a = 3, .k = 63 }, .s = "out 63, r3" },
        .{ .f = .rjmp, .o = .{ .k = -1 }, .s = "rjmp .-2" },
        .{ .f = .brbs, .o = .{ .b = 1, .k = 2 }, .s = "brbs 1, .+4" },
        .{ .f = .call, .o = .{ .k = 0x1ffff }, .s = "call 262142" },
    };
    for (cases) |c| {
        var w: std.Io.Writer = .fixed(&buf);
        try format(&w, .{ .f = c.f, .o = c.o, .n = 1 });
        try std.testing.expectEqualStrings(c.s, w.buffered());
    }
}
