//! The fonts of PDF for text (ISO 32000-2, 9.5 to 9.10): the code of
//! each glyph of a string, its Unicode, and its width. Simple fonts
//! (Type 1, TrueType, Type 3) have their encoding, `/Differences`, and
//! `/Widths`, and the 14 standard fonts their widths from
//! `fontdata.zig`. Type 0 fonts have their CMap and `/W`. `/ToUnicode`
//! comes first for each kind.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const cmap = @import("cmap.zig");
const fontdata = @import("fontdata.zig");
const glyph = @import("glyph.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;
const Dict = obj.Dict;

pub const Kind = enum { simple, type0, type3 };

pub const Glyph = struct {
    code: u32,
    /// The CID of a Type 0 font, else the code.
    cid: u32,
    /// The bytes of the code.
    len: u8,
    /// The Unicode of the glyph, empty for none.
    text: []const u21,
    /// The width in text space: 0.5 is half the font size.
    width: f64,
    /// A one-byte code 32, to which the word spacing applies.
    space: bool,
};

const CidWidth = struct { lo: u32, hi: u32, w: f64 };

pub const Font = struct {
    kind: Kind = .simple,
    /// `/BaseFont` with no subset tag.
    name: []const u8 = "",
    ascent: f64 = 0.75,
    descent: f64 = -0.25,
    // Simple fonts.
    uni: [256][]const u21 = @splat(&.{}),
    widths: [256]f64 = @splat(0),
    // Type 0 fonts.
    enc: cmap.CMap = .{ .identity = true },
    /// The code is its Unicode (a UCS-2 CMap with no ToUnicode).
    ucs: bool = false,
    cid_widths: []const CidWidth = &.{},
    dw: f64 = 1,
    to_unicode: ?cmap.CMap = null,
    vertical: bool = false,
    /// A buffer for `next`.
    buf: [8]u21 = undefined,
    /// The font dictionary.
    dict: ?Dict = null,
    /// The glyph names of `/Differences` of a simple font.
    names: [256][]const u8 = @splat(""),
    /// A simple font with the encoding of its program, and the flag
    /// Symbolic of its descriptor.
    builtin: bool = false,
    symbolic: bool = false,
    /// The font program for the outlines (glyph.zig), loaded once.
    prog: ?*glyph.Program = null,
    prog_tried: bool = false,

    /// The glyph of the code at the start of `bytes`.
    pub fn next(f: *Font, bytes: []const u8) Glyph {
        if (f.kind == .type0) {
            const c = f.enc.next(bytes);
            const len: u8 = @intCast(@max(c.len, 1));
            const cid = f.enc.cid(c.code, c.len) orelse 0;
            var text: []const u21 = &.{};
            if (f.to_unicode) |*tu| {
                if (tu.unicode(c.code, c.len, &f.buf)) |s| text = s;
            }
            if (text.len == 0 and f.ucs and c.code > 0 and c.code <= 0x10FFFF) {
                f.buf[0] = @intCast(c.code);
                text = f.buf[0..1];
            }
            return .{ .code = c.code, .cid = cid, .len = len, .text = text, .width = f.cidWidth(cid), .space = false };
        }
        const code = bytes[0];
        var text: []const u21 = f.uni[code];
        if (f.to_unicode) |*tu| {
            if (tu.unicode(code, 1, &f.buf)) |s| text = s;
        }
        return .{ .code = code, .cid = code, .len = 1, .text = text, .width = f.widths[code], .space = code == 32 };
    }

    fn cidWidth(f: *const Font, cid: u32) f64 {
        var lo: usize = 0;
        var hi: usize = f.cid_widths.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const r = f.cid_widths[mid];
            if (cid < r.lo) {
                hi = mid;
            } else if (cid > r.hi) {
                lo = mid + 1;
            } else return r.w;
        }
        return f.dw;
    }
};

// ---- Encodings ----

pub const win_ansi_high = [32]u21{
    0x20AC, 0,      0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0,      0x017D, 0,
    0,      0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0,      0x017E, 0x0178,
};

const mac_roman_high = [128]u21{
    0xC4,   0xC5,   0xC7,   0xC9,   0xD1,   0xD6,   0xDC,   0xE1,   0xE0,   0xE2,   0xE4,   0xE3,   0xE5,   0xE7,   0xE9,   0xE8,
    0xEA,   0xEB,   0xED,   0xEC,   0xEE,   0xEF,   0xF1,   0xF3,   0xF2,   0xF4,   0xF6,   0xF5,   0xFA,   0xF9,   0xFB,   0xFC,
    0x2020, 0xB0,   0xA2,   0xA3,   0xA7,   0x2022, 0xB6,   0xDF,   0xAE,   0xA9,   0x2122, 0xB4,   0xA8,   0x2260, 0xC6,   0xD8,
    0x221E, 0xB1,   0x2264, 0x2265, 0xA5,   0xB5,   0x2202, 0x2211, 0x220F, 0x03C0, 0x222B, 0xAA,   0xBA,   0x03A9, 0xE6,   0xF8,
    0xBF,   0xA1,   0xAC,   0x221A, 0x0192, 0x2248, 0x2206, 0xAB,   0xBB,   0x2026, 0xA0,   0xC0,   0xC3,   0xD5,   0x0152, 0x0153,
    0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0xF7,   0x25CA, 0xFF,   0x0178, 0x2044, 0xA4,   0x2039, 0x203A, 0xFB01, 0xFB02,
    0x2021, 0xB7,   0x201A, 0x201E, 0x2030, 0xC2,   0xCA,   0xC1,   0xCB,   0xC8,   0xCD,   0xCE,   0xCF,   0xCC,   0xD3,   0xD4,
    0xF8FF, 0xD2,   0xDA,   0xDB,   0xD9,   0x0131, 0x02C6, 0x02DC, 0xAF,   0x02D8, 0x02D9, 0x02DA, 0xB8,   0x02DD, 0x02DB, 0x02C7,
};

const Base = enum { standard, win_ansi, mac_roman, builtin };

fn baseCode(base: Base, code: u8) u21 {
    return switch (base) {
        .standard, .builtin => fontdata.standard[code],
        .win_ansi => if (code >= 0x80 and code < 0xA0) win_ansi_high[code - 0x80] else if (code >= 0x20 and code != 0x7F) code else 0,
        .mac_roman => if (code >= 0x80) mac_roman_high[code - 0x80] else if (code >= 0x20 and code != 0x7F) code else 0,
    };
}

// ---- Glyph names ----

fn aglFind(name: []const u8) ?u32 {
    var lo: usize = 0;
    var hi: usize = fontdata.agl_codes.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const s = fontdata.agl_names[fontdata.agl_offsets[mid]..fontdata.agl_offsets[mid + 1]];
        switch (std.mem.order(u8, s, name)) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => return fontdata.agl_codes[mid],
        }
    }
    return null;
}

/// The Unicode of a glyph name (the rules of the Adobe Glyph List
/// specification): the list, `uniXXXX...`, `uXXXX` to `uXXXXXX`, a
/// ligature `a_b`, and a suffix after a period.
pub fn glyphUnicode(a: std.mem.Allocator, name0: []const u8) ![]const u21 {
    const name = if (std.mem.indexOfScalar(u8, name0, '.')) |i| name0[0..i] else name0;
    if (name.len == 0 or name.len > 64) return &.{};
    if (std.mem.indexOfScalar(u8, name, '_')) |_| {
        var out: std.ArrayList(u21) = .empty;
        var it = std.mem.splitScalar(u8, name, '_');
        while (it.next()) |part| try out.appendSlice(a, try glyphUnicode(a, part));
        return out.items;
    }
    if (aglFind(name)) |c| {
        if (c >= 0x200000) return fontdata.agl_multi[c - 0x200000];
        const one = try a.alloc(u21, 1);
        one[0] = @intCast(c);
        return one;
    }
    if (std.mem.startsWith(u8, name, "uni") and name.len >= 7 and (name.len - 3) % 4 == 0) {
        var out: std.ArrayList(u21) = .empty;
        var i: usize = 3;
        while (i + 4 <= name.len) : (i += 4) {
            const v = std.fmt.parseInt(u21, name[i .. i + 4], 16) catch return &.{};
            if (v >= 0xD800 and v <= 0xDFFF) return &.{};
            try out.append(a, v);
        }
        return out.items;
    }
    if (name[0] == 'u' and name.len >= 5 and name.len <= 7) {
        const v = std.fmt.parseInt(u32, name[1..], 16) catch return &.{};
        if (v > 0x10FFFF or (v >= 0xD800 and v <= 0xDFFF)) return &.{};
        const one = try a.alloc(u21, 1);
        one[0] = @intCast(v);
        return one;
    }
    return &.{};
}

// ---- The 14 standard fonts ----

/// The standard font of a name, with the names of the same metrics:
/// Arial for Helvetica, Times New Roman for Times, Courier New for
/// Courier.
pub fn standardFont(name: []const u8) ?*const fontdata.Std {
    var buf: [64]u8 = undefined;
    var n: usize = 0;
    for (name) |c| {
        if (n == buf.len) break;
        if (std.ascii.isAlphanumeric(c)) {
            buf[n] = std.ascii.toLower(c);
            n += 1;
        }
    }
    const s = buf[0..n];
    const bold = std.mem.indexOf(u8, s, "bold") != null;
    const italic = std.mem.indexOf(u8, s, "italic") != null or std.mem.indexOf(u8, s, "oblique") != null;
    const family: usize = if (std.mem.startsWith(u8, s, "helvetica") or std.mem.startsWith(u8, s, "arial"))
        0
    else if (std.mem.startsWith(u8, s, "times"))
        4
    else if (std.mem.startsWith(u8, s, "courier"))
        8
    else if (std.mem.startsWith(u8, s, "symbol"))
        return &fontdata.fonts[12]
    else if (std.mem.startsWith(u8, s, "zapfdingbats") or std.mem.startsWith(u8, s, "dingbats"))
        return &fontdata.fonts[13]
    else
        return null;
    // The order of each family: regular, bold, italic, bold italic.
    const style: usize = if (bold and italic) 3 else if (bold) 1 else if (italic) 2 else 0;
    return &fontdata.fonts[family + style];
}

fn stdWidth(s: *const fontdata.Std, u: u21) ?f64 {
    var lo: usize = 0;
    var hi: usize = s.widths.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const cp = s.widths[mid] >> 11;
        if (cp < u) {
            lo = mid + 1;
        } else if (cp > u) {
            hi = mid;
        } else return @as(f64, @floatFromInt(s.widths[mid] & 0x7FF)) / 1000;
    }
    return null;
}

// ---- Loading ----

fn num(d: *Document, o: ?Object) ?f64 {
    return d.resolve(o orelse return null).number();
}

/// The built-in encoding of an embedded Type 1 program: its lines
/// `dup CODE /NAME put` before `eexec`.
fn type1Encoding(d: *Document, a: std.mem.Allocator, f: *Font, desc: Dict) void {
    const ff = d.resolve(desc.get("FontFile") orelse return);
    if (ff != .stream) return;
    const data = d.streamDataIn(a, ff.stream) catch return;
    const end = std.mem.indexOf(u8, data, "eexec") orelse @min(data.len, 1 << 16);
    var it = std.mem.tokenizeAny(u8, data[0..end], " \t\r\n");
    var prev: [3][]const u8 = .{ "", "", "" };
    while (it.next()) |w| {
        if (std.mem.eql(u8, w, "put") and std.mem.eql(u8, prev[0], "dup") and prev[2].len > 1 and prev[2][0] == '/') {
            const code = std.fmt.parseInt(u8, prev[1], 10) catch {
                prev = .{ prev[1], prev[2], w };
                continue;
            };
            f.uni[code] = glyphUnicode(a, prev[2][1..]) catch &.{};
        }
        prev = .{ prev[1], prev[2], w };
    }
}

/// The font of a font dictionary.
pub fn load(d: *Document, a: std.mem.Allocator, fd: Dict) !*Font {
    const f = try a.create(Font);
    f.* = .{ .dict = fd };
    const sub = d.resolve(fd.get("Subtype") orelse Object.null);
    const base = d.resolve(fd.get("BaseFont") orelse Object.null);
    if (base == .name) {
        const n = base.name;
        // A subset tag: six capitals and a plus sign.
        f.name = if (n.len > 7 and n[6] == '+') n[7..] else n;
    }
    if (fd.get("ToUnicode")) |tu| {
        const s = d.resolve(tu);
        if (s == .stream) {
            if (d.streamDataIn(a, s.stream)) |data| {
                f.to_unicode = try cmap.parse(a, data);
            } else |_| {}
        }
    }
    if (sub.isName("Type0")) {
        try loadType0(d, a, f, fd);
        return f;
    }
    f.kind = if (sub.isName("Type3")) .type3 else .simple;
    const std14 = if (f.kind == .simple) standardFont(f.name) else null;
    const desc_o = d.resolve(fd.get("FontDescriptor") orelse Object.null);
    const desc: ?Dict = if (desc_o == .dict) desc_o.dict else null;
    var flags: i64 = 0;
    if (desc) |de| {
        flags = d.resolve(de.get("Flags") orelse Object.null).integer() orelse 0;
        const asc = num(d, de.get("Ascent")) orelse 0;
        const dsc = num(d, de.get("Descent")) orelse 0;
        if (asc > 0) f.ascent = asc / 1000;
        if (dsc < 0) f.descent = dsc / 1000;
    } else if (std14) |s| {
        f.ascent = @as(f64, @floatFromInt(if (s.metrics.ascent > 0) s.metrics.ascent else s.metrics.bbox[3])) / 1000;
        f.descent = @as(f64, @floatFromInt(if (s.metrics.descent < 0) s.metrics.descent else s.metrics.bbox[1])) / 1000;
    }
    // The encoding: the base, then the differences.
    const symbolic = flags & 4 != 0;
    const enc = d.resolve(fd.get("Encoding") orelse Object.null);
    var basee: Base = if (sub.isName("TrueType")) .win_ansi else .standard;
    var diffs: ?[]const Object = null;
    const enc_name: ?[]const u8 = switch (enc) {
        .name => |n| n,
        .dict => |ed| blk: {
            const dv = d.resolve(ed.get("Differences") orelse Object.null);
            if (dv == .array) diffs = dv.array;
            const be = d.resolve(ed.get("BaseEncoding") orelse Object.null);
            break :blk if (be == .name) be.name else null;
        },
        else => null,
    };
    if (enc_name) |n| {
        if (std.mem.eql(u8, n, "WinAnsiEncoding")) basee = .win_ansi;
        if (std.mem.eql(u8, n, "MacRomanEncoding")) basee = .mac_roman;
        if (std.mem.eql(u8, n, "StandardEncoding")) basee = .standard;
    } else if (std14 != null and std14.?.codes != null) {
        basee = .builtin;
    } else if (symbolic and desc != null and desc.?.get("FontFile") != null) {
        basee = .builtin;
    }
    for (0..256) |c| {
        const u = baseCode(basee, @intCast(c));
        if (u != 0) {
            const one = try a.alloc(u21, 1);
            one[0] = u;
            f.uni[c] = one;
        }
    }
    f.symbolic = symbolic;
    f.builtin = basee == .builtin;
    if (basee == .builtin) {
        if (std14) |s| if (s.codes) |codes| for (0..256) |c| {
            f.uni[c] = &.{};
            if (codes[c] != 0) {
                const one = try a.alloc(u21, 1);
                one[0] = codes[c];
                f.uni[c] = one;
            }
        };
        if (desc) |de| type1Encoding(d, a, f, de);
    }
    if (diffs) |arr| {
        var code: usize = 0;
        for (arr) |item| {
            const v = d.resolve(item);
            switch (v) {
                .int => |i| code = @intCast(std.math.clamp(i, 0, 256)),
                .name => |n| {
                    if (code < 256) {
                        f.uni[code] = try glyphUnicode(a, n);
                        f.names[code] = n;
                    }
                    code += 1;
                },
                else => {},
            }
        }
    }
    // The widths: /Widths, else the standard font, else the missing width.
    const missing = if (desc) |de| (num(d, de.get("MissingWidth")) orelse 0) / 1000 else 0;
    var scale: f64 = 0.001;
    if (f.kind == .type3) {
        const fm = d.resolve(fd.get("FontMatrix") orelse Object.null);
        if (fm == .array and fm.array.len >= 4) scale = d.resolve(fm.array[0]).number() orelse 0.001;
        f.ascent = 0.8;
        f.descent = -0.2;
    }
    for (&f.widths) |*w| w.* = missing;
    if (std14) |s| for (0..256) |c| {
        if (s.code_widths) |cw| {
            f.widths[c] = @as(f64, @floatFromInt(cw[c])) / 1000;
        } else if (f.uni[c].len > 0) {
            if (stdWidth(s, f.uni[c][0])) |w| f.widths[c] = w;
        }
    };
    const ws = d.resolve(fd.get("Widths") orelse Object.null);
    if (ws == .array) {
        const first = d.resolve(fd.get("FirstChar") orelse Object.null).integer() orelse 0;
        for (ws.array, 0..) |w, i| {
            const c = first +| @as(i64, @intCast(i));
            if (c < 0 or c > 255) continue;
            if (d.resolve(w).number()) |x| f.widths[@intCast(c)] = x * scale;
        }
    }
    return f;
}

fn loadType0(d: *Document, a: std.mem.Allocator, f: *Font, fd: Dict) !void {
    f.kind = .type0;
    const enc = d.resolve(fd.get("Encoding") orelse Object.null);
    switch (enc) {
        .name => |n| {
            f.vertical = std.mem.endsWith(u8, n, "-V");
            // A predefined CMap of Unicode: the code is the character.
            if (std.mem.indexOf(u8, n, "UCS2") != null or std.mem.indexOf(u8, n, "UTF16") != null) f.ucs = true;
        },
        .stream => |s| {
            if (d.streamDataIn(a, s)) |data| {
                f.enc = try cmap.parse(a, data);
                if (f.enc.spaces.len == 0 and f.enc.ranges.len == 0) f.enc.identity = true;
                f.vertical = f.enc.vertical;
            } else |_| {}
        },
        else => {},
    }
    const dfs = d.resolve(fd.get("DescendantFonts") orelse Object.null);
    if (dfs != .array or dfs.array.len == 0) return;
    const cf = d.resolve(dfs.array[0]);
    if (cf != .dict) return;
    const desc = d.resolve(cf.dict.get("FontDescriptor") orelse Object.null);
    if (desc == .dict) {
        const asc = num(d, desc.dict.get("Ascent")) orelse 0;
        const dsc = num(d, desc.dict.get("Descent")) orelse 0;
        if (asc > 0) f.ascent = asc / 1000;
        if (dsc < 0) f.descent = dsc / 1000;
    }
    f.dw = (num(d, cf.dict.get("DW")) orelse 1000) / 1000;
    const w = d.resolve(cf.dict.get("W") orelse Object.null);
    if (w != .array) return;
    var out: std.ArrayList(CidWidth) = .empty;
    var i: usize = 0;
    const arr = w.array;
    while (i < arr.len and out.items.len < cmap.max_ranges) {
        const c0 = d.resolve(arr[i]).integer() orelse break;
        if (i + 1 >= arr.len or c0 < 0) break;
        const x = d.resolve(arr[i + 1]);
        if (x == .array) {
            for (x.array, 0..) |wv, k| {
                const cid = c0 +| @as(i64, @intCast(k));
                if (cid > std.math.maxInt(u32)) break;
                try out.append(a, .{ .lo = @intCast(cid), .hi = @intCast(cid), .w = (d.resolve(wv).number() orelse 0) / 1000 });
            }
            i += 2;
        } else {
            const c1 = x.integer() orelse break;
            if (i + 2 >= arr.len) break;
            const wv = d.resolve(arr[i + 2]).number() orelse 0;
            if (c1 >= c0 and c1 <= std.math.maxInt(u32)) try out.append(a, .{ .lo = @intCast(c0), .hi = @intCast(c1), .w = wv / 1000 });
            i += 3;
        }
    }
    std.sort.pdq(CidWidth, out.items, {}, struct {
        fn lt(_: void, p: CidWidth, q: CidWidth) bool {
            return p.lo < q.lo;
        }
    }.lt);
    f.cid_widths = out.items;
}

const t = std.testing;

test "glyph names to Unicode" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualSlices(u21, &.{'A'}, try glyphUnicode(a, "A"));
    try t.expectEqualSlices(u21, &.{0xE9}, try glyphUnicode(a, "eacute"));
    try t.expectEqualSlices(u21, &.{0xFB01}, try glyphUnicode(a, "fi"));
    try t.expectEqualSlices(u21, &.{ 'f', 'f', 'i' }, try glyphUnicode(a, "f_f_i"));
    try t.expectEqualSlices(u21, &.{ 0x41, 0x42 }, try glyphUnicode(a, "uni00410042"));
    try t.expectEqualSlices(u21, &.{0x1F600}, try glyphUnicode(a, "u1F600"));
    try t.expectEqualSlices(u21, &.{'a'}, try glyphUnicode(a, "a.sc"));
    try t.expectEqual(0, (try glyphUnicode(a, "g123")).len);
    try t.expectEqual(0, (try glyphUnicode(a, "uniD800")).len);
}

test "the standard fonts and their aliases" {
    try t.expectEqualStrings("Helvetica-Bold", standardFont("Arial,Bold").?.name);
    try t.expectEqualStrings("Times-BoldItalic", standardFont("TimesNewRomanPS-BoldItalicMT").?.name);
    try t.expectEqualStrings("Courier", standardFont("CourierNewPSMT").?.name);
    try t.expectEqualStrings("Symbol", standardFont("Symbol").?.name);
    try t.expect(standardFont("Garamond") == null);
    try t.expectEqual(@as(?f64, 0.667), stdWidth(standardFont("Helvetica").?, 'A'));
    try t.expectEqual(@as(?f64, 0.6), stdWidth(standardFont("Courier").?, 'i'));
}

test "the base encodings" {
    try t.expectEqual(@as(u21, 0x20AC), baseCode(.win_ansi, 0x80));
    try t.expectEqual(@as(u21, 0xE9), baseCode(.win_ansi, 0xE9));
    try t.expectEqual(@as(u21, 0xE9), baseCode(.mac_roman, 0x8E));
    try t.expectEqual(@as(u21, 0x2019), baseCode(.standard, 0x27));
}

test "a font with numbers at the ends of the range of integers" {
    // FirstChar near the largest integer, and a CID range of /W that
    // starts there, made an integer overflow (fuzz).
    const bytes =
        \\%PDF-1.4
        \\1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj
        \\3 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /FirstChar 9223372036854775806 /Widths [1 2 3 4] >> endobj
        \\4 0 obj << /Type /Font /Subtype /Type0 /Encoding /Identity-H /DescendantFonts [<< /W [9223372036854775806 [1 2 3 4] -9223372036854775807 [5]] >>] >> endobj
        \\trailer << /Root 1 0 R >>
    ;
    const d = try Document.open(t.allocator, bytes, .{});
    defer d.deinit();
    for ([_]u32{ 3, 4 }) |n| {
        const f = try load(d, d.arena(), d.load(.{ .num = n, .gen = 0 }).?.dict);
        _ = f.next("\x00\x41");
    }
}
