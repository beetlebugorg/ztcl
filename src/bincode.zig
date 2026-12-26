//! `binary encode` and `binary decode`: hex, base64, and uuencode.
//!
//! Each form walks its data one time. The strict decoders stop at the first
//! character that their form does not have and name its place, and the loose
//! ones pass over it. Hex and base64 have a fast path with vectors for long data.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ucd = @import("ucd.zig");
const more = @import("more.zig");
const Value = more.Value;
const Interp = more.Interp;
const Error = more.Error;
const eql = more.eql;
const isAscii = more.isAscii;
const bytesStrict = more.bytesStrict;
const decodeText = more.decodeText;
const bytesValue = more.bytesValue;
const asciiValue = more.asciiValue;

/// The error of an unknown option `o`, with the error code of the option
/// table of Tcl.
fn badOption(it: *Interp, o: []const u8, comptime names: []const u8) Error {
    return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be " ++ names, .{o});
}

fn uuChar(v: u32) u8 {
    return if (v == 0) '`' else @intCast(v + 32);
}

/// `binary encode uuencode` and `binary decode uuencode`.
fn uuCode(it: *Interp, argv: []const Value, encode: bool) Error!Value {
    const a = it.alloc();
    if (argv.len < 4) {
        if (encode) return it.wrongArgs("binary encode uuencode ?-maxlen len? ?-wrapchar char? data");
        return it.wrongArgs("binary decode uuencode ?options? data");
    }
    // `binary encode` takes option/value pairs before one data argument,
    // so the count is odd; `binary decode` takes one flag at most before
    // the data. Tcl counts the arguments before it reads an option.
    if (encode) {
        if (argv.len % 2 == 1) return it.wrongArgs("binary encode uuencode ?-maxlen len? ?-wrapchar char? data");
    } else if (argv.len > 5) return it.wrongArgs("binary decode uuencode ?options? data");
    var strict = false;
    var maxlen: i64 = 61;
    var wrap: []const u8 = "\n";
    var i: usize = 3;
    while (i < argv.len - 1) : (i += 1) {
        const o = try it.str(argv[i]);
        if (!encode and eql(o, "-strict")) {
            strict = true;
        } else if (encode and eql(o, "-maxlen") and i + 1 < argv.len - 1) {
            i += 1;
            maxlen = try it.cInt(argv[i]);
            if (maxlen < 5 or maxlen > 85) return it.failCode("TCL BINARY ENCODE LINE_LENGTH", "line length out of range", .{});
        } else if (encode and eql(o, "-wrapchar") and i + 1 < argv.len - 1) {
            i += 1;
            wrap = try it.str(argv[i]);
            // A decoder reads the text up to the newline as a part of
            // the line, so only a tab, VT, FF, and CR can be there.
            for (wrap) |c| switch (c) {
                '\t', 0x0B, 0x0C, '\r' => {},
                '\n' => break,
                else => return it.failCode("TCL BINARY ENCODE WRAPCHAR", "invalid wrapchar; will defeat decoding", .{}),
            };
        } else if (encode) {
            return badOption(it, o, "-maxlen or -wrapchar");
        } else return badOption(it, o, "-strict");
    }
    const src = argv[argv.len - 1];
    const data = try if (encode) bytesStrict(it, src) else decodeText(it, src);
    var out: std.ArrayList(u8) = .empty;
    if (encode) {
        const bytes = data;
        const per_line: usize = @intCast(@divFloor(maxlen - 1, 4) * 3);
        var k: usize = 0;
        while (k < bytes.len) {
            const n = @min(per_line, bytes.len - k);
            try out.append(a, uuChar(@intCast(n)));
            var g: usize = 0;
            while (g < n) : (g += 3) {
                const left = n - g;
                const b0: u32 = bytes[k + g];
                const b1: u32 = if (left > 1) bytes[k + g + 1] else 0;
                const b2: u32 = if (left > 2) bytes[k + g + 2] else 0;
                try out.append(a, uuChar(b0 >> 2));
                try out.append(a, uuChar((b0 & 3) << 4 | b1 >> 4));
                if (left > 1) try out.append(a, uuChar((b1 & 15) << 2 | b2 >> 6));
                if (left > 2) try out.append(a, uuChar(b2 & 63));
            }
            try out.appendSlice(a, wrap);
            k += n;
        }
        return if (isAscii(wrap)) asciiValue(it, out.items) else bytesValue(it, out.items);
    }
    return bytesValue(it, if (strict) try uuStrict(it, src, data) else try uuLoose(it, src, data));
}

/// `binary decode uuencode -strict`, as Tcl reads it: the groups of
/// `uuLoose`, with these checks. A character outside the 64 of uuencode
/// is an error, and so is white space other than a space before a
/// length character. A newline in a group, also at its start, is an
/// error: a whole line stops before its newline; other white space sets a place as a
/// character outside the 64 does in `uuLoose`. At the
/// end of the text a short group has the value 32 in each missing place,
/// and a line with fewer bytes than its length is an error. The newline
/// after a whole line is skipped.
fn uuStrict(it: *Interp, src: Value, data: []const u8) Error![]const u8 {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    const short = "short uuencode data";
    var pos: usize = 0;
    while (pos < data.len) {
        const c = data[pos];
        if (c < ' ' or c > '`') return badChar(it, "uuencode character", src, pos);
        const want: usize = (c - 32) & 63;
        pos += 1;
        var made: usize = 0;
        while (true) {
            var vals = [4]u32{ 32, 32, 32, 32 };
            var have: usize = 0;
            var cut = false;
            while (have < 4 and pos < data.len) {
                const d = data[pos];
                if (d == '\n') {
                    cut = true;
                    break;
                }
                pos += 1;
                // White space sets the place that the next character
                // sets again, as in `uuLoose`.
                vals[have] = (d -% 32) & 63;
                if (d != ' ' and std.ascii.isWhitespace(d)) continue;
                if (d < ' ' or d > '`') return badChar(it, "uuencode character", src, pos - 1);
                have += 1;
            }
            // A whole line stops before its newline, so a newline in a
            // group, also at its start, cuts the line short.
            if (cut) return it.failCode("TCL BINARY DECODE SHORT", short, .{});
            const v = vals[0] << 18 | vals[1] << 12 | vals[2] << 6 | vals[3];
            for ([3]u8{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v) }) |b| {
                if (made < want) {
                    try out.append(a, b);
                    made += 1;
                }
            }
            if (made >= want or pos >= data.len) break;
        }
        if (made < want) return it.failCode("TCL BINARY DECODE SHORT", short, .{});
        if (pos < data.len and data[pos] == '\n') pos += 1;
    }
    return out.items;
}

/// `binary decode uuencode` with no `-strict`, as Tcl reads it. Each
/// line is a length character and then groups of 4 characters, at least
/// one group, until the line has its bytes; the next character starts
/// the next line, with or without a newline. White space other than a
/// space before a length character is skipped. In a group, a character outside the 64 of
/// uuencode sets the place that the next character then sets again, and
/// a place with no character has the value 32. A group gives its bytes
/// up to the length of the line. A length character outside the 64 is
/// an error.
fn uuLoose(it: *Interp, src: Value, data: []const u8) Error![]const u8 {
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    var pos: usize = 0;
    while (pos < data.len) {
        const c = data[pos];
        // A space is the length 0, so it is not skipped.
        if (c != ' ' and std.ascii.isWhitespace(c)) {
            pos += 1;
            continue;
        }
        if (c < ' ' or c > '`') return badChar(it, "uuencode character", src, pos);
        const want: usize = (c - 32) & 63;
        pos += 1;
        var made: usize = 0;
        while (true) {
            var vals = [4]u32{ 32, 32, 32, 32 };
            var have: usize = 0;
            while (have < 4 and pos < data.len) : (pos += 1) {
                const d = data[pos];
                vals[have] = (d -% 32) & 63;
                if (d >= ' ' and d <= '`') have += 1;
            }
            const v = vals[0] << 18 | vals[1] << 12 | vals[2] << 6 | vals[3];
            for ([3]u8{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v) }) |b| {
                if (made < want) {
                    try out.append(a, b);
                    made += 1;
                }
            }
            if (made >= want or pos >= data.len) break;
        }
    }
    return out.items;
}

const b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub const b64_simd = @import("b64_simd");

/// True when the vector loops of `b64_simd` run on this CPU. On x86-64
/// the module has the AVX2 features of src/crypto, so it needs the
/// check of `aead.impl`.
pub fn simd64() bool {
    if (!b64_simd.enabled) return false;
    if (@import("builtin").cpu.arch != .x86_64) return true;
    return @import("tls/aead.zig").impl() == .x86_avx2;
}

const hex_digits = "0123456789abcdef";

/// `binary encode` and `binary decode` for hex and base64.
pub fn binaryCode(it: *Interp, argv: []const Value, encode: bool) Error!Value {
    const a = it.alloc();
    if (argv.len < 3) {
        if (encode) return it.wrongArgs("binary encode subcommand ?arg ...?");
        return it.wrongArgs("binary decode subcommand ?arg ...?");
    }
    const form = try it.str(argv[2]);
    const is_hex = eql(form, "hex");
    if (eql(form, "uuencode")) return uuCode(it, argv, encode);
    if (!is_hex and !eql(form, "base64")) return it.failWord("TCL LOOKUP SUBCOMMAND", form, "unknown subcommand \"{s}\": must be base64, hex, or uuencode", .{form});
    if (argv.len < 4) {
        if (encode) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary encode {s} {s}\"", .{ form, if (is_hex) "data" else "?-maxlen len? ?-wrapchar char? data" });
        return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary decode {s} ?options? data\"", .{form});
    }
    // `binary encode base64` takes option/value pairs before one data
    // argument, so the count is odd; `binary encode hex` takes the data
    // only; `binary decode` takes one flag at most before the data. Tcl
    // counts the arguments before it reads an option.
    if (encode) {
        if (is_hex) {
            if (argv.len != 4) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary encode hex data\"", .{});
        } else if (argv.len % 2 == 1) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary encode base64 ?-maxlen len? ?-wrapchar char? data\"", .{});
    } else if (argv.len > 5) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"binary decode {s} ?options? data\"", .{form});
    var strict = false;
    var maxlen: usize = 0;
    var wrap: []const u8 = "\n";
    var i: usize = 3;
    while (i < argv.len - 1) : (i += 1) {
        const o = try it.str(argv[i]);
        if (!encode and eql(o, "-strict")) {
            strict = true;
        } else if (encode and !is_hex and eql(o, "-maxlen") and i + 1 < argv.len - 1) {
            i += 1;
            const n = try it.int86(argv[i]);
            if (n < 0) return it.failCode("TCL BINARY ENCODE LINE_LENGTH", "line length out of range", .{});
            maxlen = @intCast(n);
        } else if (encode and !is_hex and eql(o, "-wrapchar") and i + 1 < argv.len - 1) {
            i += 1;
            wrap = try it.str(argv[i]);
        } else if (encode) {
            if (is_hex) return it.fail("wrong # args: should be \"binary encode hex data\"", .{});
            return badOption(it, o, "-maxlen or -wrapchar");
        } else return badOption(it, o, "-strict");
    }
    const src = argv[argv.len - 1];
    const data = try if (encode) bytesStrict(it, src) else decodeText(it, src);
    var out: std.ArrayList(u8) = .empty;
    if (encode) {
        const bytes = data;
        if (is_hex) {
            const hex = try a.alloc(u8, bytes.len * 2);
            const did = if (simd64()) b64_simd.hexEncode(hex, bytes) else 0;
            for (bytes[did..], did..) |b, k| hex[2 * k ..][0..2].* = .{ hex_digits[b >> 4], hex_digits[b & 15] };
            return asciiValue(it, hex);
        }
        const text = try encode64(a, bytes);
        if (maxlen == 0 or text.len <= maxlen) return asciiValue(it, text);
        // The lines of `maxlen` characters, with `wrap` after each full
        // line but the last.
        const breaks = (text.len - 1) / maxlen;
        const wrapped = try a.alloc(u8, text.len + breaks * wrap.len);
        var o: usize = 0;
        var k: usize = 0;
        while (k < text.len) : (k += maxlen) {
            const line = text[k..@min(text.len, k + maxlen)];
            @memcpy(wrapped[o..][0..line.len], line);
            o += line.len;
            if (k + maxlen < text.len) {
                @memcpy(wrapped[o..][0..wrap.len], wrap);
                o += wrap.len;
            }
        }
        return if (isAscii(wrap)) asciiValue(it, wrapped) else .{ .str = wrapped };
    }
    if (is_hex) {
        const hbuf = try a.alloc(u8, data.len / 2);
        // Whole blocks of hex digits; the loop below does the rest.
        const did = if (simd64()) b64_simd.hexDecode(hbuf, data) else 0;
        var made: usize = did / 2;
        var half: ?u8 = null;
        for (data[did..], did..) |ch, pos| {
            const d = std.fmt.charToDigit(ch, 16) catch {
                if (!strict and std.ascii.isWhitespace(ch)) continue;
                return badChar(it, "hexadecimal digit", src, pos);
            };
            if (half) |h| {
                hbuf[made] = h << 4 | d;
                made += 1;
                half = null;
            } else half = d;
        }
        // Tcl drops a last digit that has no pair, also with -strict.
        out.items = hbuf[0..made];
        return bytesValue(it, out.items);
    }
    // Each four characters give three bytes at most.
    const buf = try a.alloc(u8, data.len / 4 * 3 + 3);
    var made: usize = 0;
    // Groups of four valid characters give three bytes each. The first
    // other character ends this loop, and the loop below goes on from it.
    var start: usize = 0;
    if (simd64()) {
        start = b64_simd.decode(buf, data);
        made = start / 4 * 3;
    }
    while (start + 4 <= data.len) : (start += 4) {
        const d0 = b64_value[data[start]];
        const d1 = b64_value[data[start + 1]];
        const d2 = b64_value[data[start + 2]];
        const d3 = b64_value[data[start + 3]];
        if ((d0 | d1 | d2 | d3) >= 64) break;
        const v = @as(u32, d0) << 18 | @as(u32, d1) << 12 | @as(u32, d2) << 6 | d3;
        buf[made] = @truncate(v >> 16);
        buf[made + 1] = @truncate(v >> 8);
        buf[made + 2] = @truncate(v);
        made += 3;
    }
    // The rest goes in groups of four places, as in Tcl. With no
    // -strict, a character outside the alphabet has no place. A "=" in
    // place 2 or 3 is padding: the group is the last one, and only a "="
    // can fill its other places. With no -strict, a "=" in place 0 or 1
    // has the value 0, and in place 1 it is padding also. The end of the
    // text fills places 2 and 3 with padding.
    var pos = start;
    while (pos < data.len) {
        var v: u32 = 0;
        var cut: usize = 0;
        var slot: usize = 0;
        while (slot < 4) {
            var ch: u8 = '=';
            if (pos < data.len) {
                ch = data[pos];
                pos += 1;
            } else if (slot <= 1) {
                if (strict and slot == 1) return badBase64(it, src, pos - 1);
                cut = 3;
                break;
            }
            const d = b64_value[ch];
            if (cut > 0) {
                if (ch == '=' and slot > 1) {
                    v <<= 6;
                    cut += 1;
                } else if (strict) {
                    return badBase64(it, src, pos - 1);
                } else continue;
            } else if (d < 64) {
                v = v << 6 | d;
            } else if (ch == '=' and (slot > 1 or !strict)) {
                v <<= 6;
                if (slot > 0) cut += 1;
            } else if (strict) {
                return badBase64(it, src, pos - 1);
            } else continue;
            slot += 1;
        }
        const three = [3]u8{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v) };
        const keep = 3 - @min(cut, 3);
        @memcpy(buf[made..][0..keep], three[0..keep]);
        made += keep;
        if (cut > 0) {
            // The text ends at the padding. -strict permits no more text.
            if (strict and pos < data.len) return badBase64(it, src, pos - 1);
            break;
        }
    }
    return bytesValue(it, buf[0..made]);
}

fn badBase64(it: *Interp, src: Value, pos: usize) Error {
    return badChar(it, "base64 character", src, pos);
}

/// The error of a character that a decoder cannot read, as in Tcl: Tcl
/// 9.1 adds the number of the character. `pos` counts the characters of
/// the text `src`.
fn badChar(it: *Interp, comptime kind: []const u8, src: Value, pos: usize) Error {
    const code = "TCL BINARY DECODE INVALID";
    const s = try it.str(src);
    var i: usize = 0;
    for (0..pos) |_| i += ucd.next(s, i).len;
    const d = ucd.next(s, i);
    const ch = s[i..][0..d.len];
    if (it.tcl == .v8_6) return it.failCode(code, "invalid " ++ kind ++ " \"{s}\" at position {d}", .{ ch, pos });
    return it.failCode(code, "invalid " ++ kind ++ " \"{s}\" (U+{X:0>6}) at position {d}", .{ ch, d.cp, pos });
}

/// The value of each base64 character, and 255 for any other byte.
const b64_value: [256]u8 = blk: {
    var t: [256]u8 = @splat(255);
    for (b64, 0..) |c, i| t[c] = @intCast(i);
    break :blk t;
};

/// The two base64 characters of each 12-bit value.
const b64_pairs: [4096][2]u8 = blk: {
    @setEvalBranchQuota(20000);
    var t: [4096][2]u8 = undefined;
    for (0..4096) |v| t[v] = .{ b64[v >> 6], b64[v & 63] };
    break :blk t;
};

/// The base64 text of `bytes` with no line breaks. One allocation.
fn encode64(a: std.mem.Allocator, bytes: []const u8) Error![]const u8 {
    const out = try a.alloc(u8, (bytes.len + 2) / 3 * 4);
    var o: usize = 0;
    var k: usize = 0;
    if (simd64()) {
        k = b64_simd.encode(out, bytes);
        o = k / 3 * 4;
    }
    // Two characters for each 12 bits, from one table.
    while (k + 3 <= bytes.len) : (k += 3) {
        const v = @as(u32, bytes[k]) << 16 | @as(u32, bytes[k + 1]) << 8 | bytes[k + 2];
        out[o..][0..2].* = b64_pairs[v >> 12];
        out[o + 2 ..][0..2].* = b64_pairs[v & 0xfff];
        o += 4;
    }
    const rest = bytes.len - k;
    if (rest > 0) {
        const v = @as(u32, bytes[k]) << 16 | (if (rest > 1) @as(u32, bytes[k + 1]) << 8 else 0);
        out[o] = b64[v >> 18];
        out[o + 1] = b64[(v >> 12) & 63];
        out[o + 2] = if (rest > 1) b64[(v >> 6) & 63] else '=';
        out[o + 3] = '=';
    }
    return out;
}
