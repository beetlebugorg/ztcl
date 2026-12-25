//! The outlines of a CFF font program (Adobe TN 5176, the Compact Font
//! Format, and TN 5177, the Type 2 charstrings), of a `FontFile3` of
//! PDF or of the `CFF ` table of OpenType.
//!
//! The file is a header, then four INDEXes (names, top DICTs, strings,
//! global subroutines). The top DICT gives the offsets of the
//! charstrings, the charset (the name, or the CID, of each glyph), the
//! encoding (the glyph of each code), and the private DICT with the local
//! subroutines. A font with CIDs (`ROS`) has a font DICT for each group
//! of glyphs, with its own private DICT, and `FDSelect` gives the group
//! of each glyph.
//!
//! A Type 2 charstring is a program of numbers and operators: each
//! operator takes the numbers on the stack, as relative moves of the
//! current point. The first operator that clears the stack can have the
//! advance width as an extra number first; the hints count their stems,
//! for the size of the masks, and draw nothing. `endchar` with four
//! numbers draws an accented glyph of the standard encoding (seac). The
//! limits are 10 levels of subroutines and 65 536 operators a glyph.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const fontdata = @import("fontdata.zig");
const pen_mod = @import("pen.zig");
const Pen = pen_mod.Pen;
const M = pen_mod.M;
const Error = pen_mod.Error;

const max_subr_depth = 10;
const max_ops = 1 << 16;
const max_stack = 48;

/// The standard strings of CFF (TN 5176, appendix A), SID 0 to 390.
pub const std_strings: [391][]const u8 = blk: {
    @setEvalBranchQuota(100_000);
    const all = ".notdef space exclam quotedbl numbersign dollar percent ampersand quoteright parenleft parenright asterisk plus comma hyphen period slash zero one two three four five six seven eight nine colon semicolon less equal greater question at A B C D E F G H I J K L M N O P Q R S T U V W X Y Z bracketleft backslash bracketright asciicircum underscore quoteleft a b c d e f g h i j k l m n o p q r s t u v w x y z braceleft bar braceright asciitilde " ++
        "exclamdown cent sterling fraction yen florin section currency quotesingle quotedblleft guillemotleft guilsinglleft guilsinglright fi fl endash dagger daggerdbl periodcentered paragraph bullet quotesinglbase quotedblbase quotedblright guillemotright ellipsis perthousand questiondown grave acute circumflex tilde macron breve dotaccent dieresis ring cedilla hungarumlaut ogonek caron emdash AE ordfeminine Lslash Oslash OE ordmasculine ae dotlessi lslash oslash oe germandbls " ++
        "onesuperior logicalnot mu trademark Eth onehalf plusminus Thorn onequarter divide brokenbar degree thorn threequarters twosuperior registered minus eth multiply threesuperior copyright Aacute Acircumflex Adieresis Agrave Aring Atilde Ccedilla Eacute Ecircumflex Edieresis Egrave Iacute Icircumflex Idieresis Igrave Ntilde Oacute Ocircumflex Odieresis Ograve Otilde Scaron Uacute Ucircumflex Udieresis Ugrave Yacute Ydieresis Zcaron aacute acircumflex adieresis agrave aring atilde ccedilla eacute ecircumflex edieresis egrave iacute icircumflex idieresis igrave ntilde oacute ocircumflex odieresis ograve otilde scaron uacute ucircumflex udieresis ugrave yacute ydieresis zcaron " ++
        "exclamsmall Hungarumlautsmall dollaroldstyle dollarsuperior ampersandsmall Acutesmall parenleftsuperior parenrightsuperior twodotenleader onedotenleader zerooldstyle oneoldstyle twooldstyle threeoldstyle fouroldstyle fiveoldstyle sixoldstyle sevenoldstyle eightoldstyle nineoldstyle commasuperior threequartersemdash periodsuperior questionsmall asuperior bsuperior centsuperior dsuperior esuperior isuperior lsuperior msuperior nsuperior osuperior rsuperior ssuperior tsuperior ff ffi ffl parenleftinferior parenrightinferior Circumflexsmall hyphensuperior Gravesmall " ++
        "Asmall Bsmall Csmall Dsmall Esmall Fsmall Gsmall Hsmall Ismall Jsmall Ksmall Lsmall Msmall Nsmall Osmall Psmall Qsmall Rsmall Ssmall Tsmall Usmall Vsmall Wsmall Xsmall Ysmall Zsmall colonmonetary onefitted rupiah Tildesmall exclamdownsmall centoldstyle Lslashsmall Scaronsmall Zcaronsmall Dieresissmall Brevesmall Caronsmall Dotaccentsmall Macronsmall figuredash hypheninferior Ogoneksmall Ringsmall Cedillasmall questiondownsmall oneeighth threeeighths fiveeighths seveneighths onethird twothirds " ++
        "zerosuperior foursuperior fivesuperior sixsuperior sevensuperior eightsuperior ninesuperior zeroinferior oneinferior twoinferior threeinferior fourinferior fiveinferior sixinferior seveninferior eightinferior nineinferior centinferior dollarinferior periodinferior commainferior Agravesmall Aacutesmall Acircumflexsmall Atildesmall Adieresissmall Aringsmall AEsmall Ccedillasmall Egravesmall Eacutesmall Ecircumflexsmall Edieresissmall Igravesmall Iacutesmall Icircumflexsmall Idieresissmall Ethsmall Ntildesmall Ogravesmall Oacutesmall Ocircumflexsmall Otildesmall Odieresissmall OEsmall Oslashsmall Ugravesmall Uacutesmall Ucircumflexsmall Udieresissmall Yacutesmall Thornsmall Ydieresissmall 001.000 001.001 001.002 001.003 Black Bold Book Light Medium Regular Roman Semibold";
    var out: [391][]const u8 = undefined;
    var it = std.mem.tokenizeScalar(u8, all, ' ');
    var i: usize = 0;
    while (it.next()) |s| : (i += 1) out[i] = s;
    if (i != 391) @compileError("the standard strings of CFF are 391");
    break :blk out;
};

fn be16(d: []const u8, o: usize) error{BadFont}!u16 {
    if (o > d.len or d.len - o < 2) return error.BadFont;
    return std.mem.readInt(u16, d[o..][0..2], .big);
}

pub const Index = struct {
    data: []const u8 = "",
    count: u32 = 0,
    off_size: u8 = 1,
    offs: usize = 0,
    /// The byte before the first item: offsets count from 1.
    base: usize = 0,
    /// The offset just past the INDEX.
    end: usize = 0,

    pub fn at(data: []const u8, pos: usize) error{BadFont}!Index {
        const count = try be16(data, pos);
        if (count == 0) return .{ .data = data, .end = pos + 2 };
        if (pos + 3 > data.len) return error.BadFont;
        const os = data[pos + 2];
        if (os < 1 or os > 4) return error.BadFont;
        var x: Index = .{ .data = data, .count = count, .off_size = os, .offs = pos + 3 };
        x.base = x.offs + (@as(usize, count) + 1) * os - 1;
        x.end = x.base + try x.off(count);
        if (x.end > data.len) return error.BadFont;
        return x;
    }

    fn off(x: Index, i: usize) error{BadFont}!usize {
        const p = x.offs + i * x.off_size;
        if (p + x.off_size > x.data.len) return error.BadFont;
        var v: usize = 0;
        for (x.data[p..][0..x.off_size]) |b| v = v << 8 | b;
        return v;
    }

    pub fn get(x: Index, i: usize) error{BadFont}![]const u8 {
        if (i >= x.count) return error.BadFont;
        const a = try x.off(i);
        const b = try x.off(i + 1);
        if (a < 1 or b < a or x.base + b > x.data.len) return error.BadFont;
        return x.data[x.base + a .. x.base + b];
    }
};

/// The operators of a DICT and their operands. An escaped operator is
/// 1200 plus its second byte.
const Dict = struct {
    data: []const u8,
    pos: usize = 0,
    args: [max_stack]f64 = undefined,
    n: usize = 0,

    fn next(d: *Dict) error{BadFont}!?u16 {
        d.n = 0;
        while (d.pos < d.data.len) {
            const b = d.data[d.pos];
            d.pos += 1;
            if (b <= 21) {
                if (b == 12) {
                    if (d.pos >= d.data.len) return error.BadFont;
                    d.pos += 1;
                    return 1200 + @as(u16, d.data[d.pos - 1]);
                }
                return b;
            }
            const v: f64 = switch (b) {
                28 => blk: {
                    const x: i16 = @bitCast(try be16(d.data, d.pos));
                    d.pos += 2;
                    break :blk @floatFromInt(x);
                },
                29 => blk: {
                    if (d.pos + 4 > d.data.len) return error.BadFont;
                    const x = std.mem.readInt(i32, d.data[d.pos..][0..4], .big);
                    d.pos += 4;
                    break :blk @floatFromInt(x);
                },
                30 => try d.real(),
                32...246 => @floatFromInt(@as(i32, b) - 139),
                247...254 => blk: {
                    if (d.pos >= d.data.len) return error.BadFont;
                    const b1: i32 = d.data[d.pos];
                    d.pos += 1;
                    break :blk @floatFromInt(if (b < 251) (@as(i32, b) - 247) * 256 + b1 + 108 else -(@as(i32, b) - 251) * 256 - b1 - 108);
                },
                else => return error.BadFont,
            };
            if (d.n >= max_stack) return error.BadFont;
            d.args[d.n] = v;
            d.n += 1;
        }
        return null;
    }

    fn real(d: *Dict) error{BadFont}!f64 {
        var buf: [64]u8 = undefined;
        var n: usize = 0;
        while (true) {
            if (d.pos >= d.data.len) return error.BadFont;
            const b = d.data[d.pos];
            d.pos += 1;
            for ([2]u8{ b >> 4, b & 15 }) |nib| {
                if (nib == 15) return std.fmt.parseFloat(f64, buf[0..n]) catch 0;
                if (n + 2 > buf.len) return error.BadFont;
                switch (nib) {
                    0...9 => {
                        buf[n] = '0' + nib;
                        n += 1;
                    },
                    0xa => {
                        buf[n] = '.';
                        n += 1;
                    },
                    0xb => {
                        buf[n] = 'e';
                        n += 1;
                    },
                    0xc => {
                        buf[n] = 'e';
                        buf[n + 1] = '-';
                        n += 2;
                    },
                    0xe => {
                        buf[n] = '-';
                        n += 1;
                    },
                    else => {},
                }
            }
        }
    }

    fn int(d: *const Dict, i: usize) error{BadFont}!usize {
        if (i >= d.n) return error.BadFont;
        const v = d.args[i];
        if (!(v >= 0 and v < 1 << 30)) return error.BadFont;
        return @intFromFloat(v);
    }
};

const Private = struct { subrs: Index = .{} };

fn private(data: []const u8, size: usize, off: usize) error{BadFont}!Private {
    if (off > data.len or size > data.len - off) return error.BadFont;
    var d: Dict = .{ .data = data[off..][0..size] };
    var p: Private = .{};
    while (try d.next()) |op| {
        if (op == 19) p.subrs = try Index.at(data, off + try d.int(0));
    }
    return p;
}

pub const Font = struct {
    data: []const u8,
    charstrings: Index,
    gsubrs: Index,
    strings: Index,
    subrs: Index = .{},
    /// The SID, or the CID, of each glyph.
    sids: []const u16,
    cid: bool = false,
    /// The private DICT of each font DICT, and the group of each glyph.
    fd_subrs: []const Index = &.{},
    fd_of: []const u8 = &.{},
    cid_map: std.AutoHashMapUnmanaged(u16, u16) = .empty,
    /// The glyph of each code of the encoding of the program, 0 for none,
    /// or null for the standard encoding.
    codes: ?*[256]u16 = null,
    fm: M = .{ 0.001, 0, 0, 0.001, 0, 0 },

    pub fn init(a: std.mem.Allocator, data: []const u8) ?Font {
        return initIn(a, data) catch null;
    }

    fn initIn(a: std.mem.Allocator, data: []const u8) (error{ BadFont, OutOfMemory })!Font {
        if (data.len < 4) return error.BadFont;
        const names = try Index.at(data, data[2]);
        const tops = try Index.at(data, names.end);
        const strings = try Index.at(data, tops.end);
        const gsubrs = try Index.at(data, strings.end);
        var top: Dict = .{ .data = try tops.get(0) };
        var cs_off: ?usize = null;
        var charset: usize = 0;
        var encoding: usize = 0;
        var priv: ?[2]usize = null;
        var fdarray: ?usize = null;
        var fdselect: ?usize = null;
        var f: Font = .{ .data = data, .charstrings = .{}, .gsubrs = gsubrs, .strings = strings, .sids = &.{} };
        while (try top.next()) |op| {
            switch (op) {
                15 => charset = try top.int(0),
                16 => encoding = try top.int(0),
                17 => cs_off = try top.int(0),
                18 => priv = .{ try top.int(0), try top.int(1) },
                1207 => if (top.n == 6) {
                    for (0..6) |i| f.fm[i] = top.args[i];
                },
                1230 => f.cid = true,
                1236 => fdarray = try top.int(0),
                1237 => fdselect = try top.int(0),
                else => {},
            }
        }
        f.charstrings = try Index.at(data, cs_off orelse return error.BadFont);
        const n = f.charstrings.count;
        if (priv) |p| f.subrs = (try private(data, p[0], p[1])).subrs;
        // The charset.
        const sids = try a.alloc(u16, n);
        for (sids, 0..) |*s, i| s.* = if (charset <= 2) @intCast(@min(i, 0xFFFF)) else 0;
        if (charset > 2 and n > 0) {
            if (charset >= data.len) return error.BadFont;
            var pos = charset + 1;
            var g: usize = 1;
            switch (data[charset]) {
                0 => while (g < n) : (g += 1) {
                    sids[g] = try be16(data, pos);
                    pos += 2;
                },
                1, 2 => |fmt| while (g < n) {
                    var s = try be16(data, pos);
                    const left: usize = if (fmt == 1) blk: {
                        if (pos + 2 >= data.len) return error.BadFont;
                        break :blk data[pos + 2];
                    } else try be16(data, pos + 2);
                    pos += if (fmt == 1) 3 else 4;
                    var k: usize = 0;
                    while (k <= left and g < n) : (k += 1) {
                        sids[g] = s;
                        s +%= 1;
                        g += 1;
                    }
                },
                else => return error.BadFont,
            }
        }
        f.sids = sids;
        if (f.cid) {
            for (sids, 0..) |s, g| {
                const r = try f.cid_map.getOrPut(a, s);
                if (!r.found_existing) r.value_ptr.* = @intCast(g);
            }
            const fds = try Index.at(data, fdarray orelse return error.BadFont);
            const subrs = try a.alloc(Index, fds.count);
            for (subrs, 0..) |*s, i| {
                s.* = .{};
                var fd: Dict = .{ .data = try fds.get(i) };
                while (try fd.next()) |op| {
                    if (op == 18) s.* = (try private(data, try fd.int(0), try fd.int(1))).subrs;
                }
            }
            f.fd_subrs = subrs;
            const fo = try a.alloc(u8, n);
            @memset(fo, 0);
            if (fdselect) |pos| {
                if (pos >= data.len) return error.BadFont;
                switch (data[pos]) {
                    0 => {
                        if (pos + 1 + n > data.len) return error.BadFont;
                        @memcpy(fo, data[pos + 1 ..][0..n]);
                    },
                    3 => {
                        const nr = try be16(data, pos + 1);
                        for (0..nr) |r| {
                            const at = pos + 3 + 3 * r;
                            const first = try be16(data, at);
                            if (at + 2 >= data.len) return error.BadFont;
                            const fd = data[at + 2];
                            const next = try be16(data, at + 3);
                            var g: usize = first;
                            while (g < next and g < n) : (g += 1) fo[g] = fd;
                        }
                    },
                    else => {},
                }
            }
            f.fd_of = fo;
        } else if (encoding > 1) {
            if (encoding >= data.len) return error.BadFont;
            const codes = try a.create([256]u16);
            codes.* = @splat(0);
            const fmt = data[encoding];
            var pos = encoding + 1;
            if (pos >= data.len) return error.BadFont;
            const cnt = data[pos];
            pos += 1;
            var g: u16 = 1;
            if (fmt & 0x7F == 0) {
                for (0..cnt) |_| {
                    if (pos >= data.len) return error.BadFont;
                    codes[data[pos]] = g;
                    pos += 1;
                    g += 1;
                }
            } else if (fmt & 0x7F == 1) {
                for (0..cnt) |_| {
                    if (pos + 1 >= data.len) return error.BadFont;
                    const first = data[pos];
                    const left = data[pos + 1];
                    pos += 2;
                    for (0..@as(usize, left) + 1) |k| {
                        if (first + k < 256) codes[first + k] = g;
                        g +%= 1;
                    }
                }
            }
            if (fmt & 0x80 != 0 and pos < data.len) {
                const ns = data[pos];
                pos += 1;
                for (0..ns) |_| {
                    if (pos >= data.len) break;
                    const code = data[pos];
                    const sid = try be16(data, pos + 1);
                    pos += 3;
                    for (sids, 0..) |s, gi| {
                        if (s == sid) {
                            codes[code] = @intCast(gi);
                            break;
                        }
                    }
                }
            }
            f.codes = codes;
        }
        return f;
    }

    fn string(f: *const Font, sid: u16) []const u8 {
        if (sid < std_strings.len) return std_strings[sid];
        return f.strings.get(sid - std_strings.len) catch "";
    }

    pub fn gidOfName(f: *const Font, name: []const u8) ?u32 {
        if (f.cid) return null;
        for (f.sids, 0..) |s, g| {
            if (g > 0 and std.mem.eql(u8, f.string(s), name)) return @intCast(g);
        }
        return null;
    }

    pub fn gidOfCid(f: *const Font, cid: u32) ?u32 {
        if (cid > 0xFFFF) return null;
        const g = f.cid_map.get(@intCast(cid)) orelse return null;
        return g;
    }

    pub fn gidOfCode(f: *const Font, code: u8) ?u32 {
        if (f.codes) |c| return if (c[code] == 0) null else c[code];
        return f.stdGid(code);
    }

    /// The glyph of a code of the standard encoding, by its name.
    fn stdGid(f: *const Font, code: u8) ?u32 {
        const u = fontdata.standard[code];
        if (u == 0) return null;
        var it = std.mem.indexOfScalarPos(u32, &fontdata.agl_codes, 0, u);
        while (it) |i| : (it = std.mem.indexOfScalarPos(u32, &fontdata.agl_codes, i + 1, u)) {
            if (f.gidOfName(fontdata.agl_names[fontdata.agl_offsets[i]..fontdata.agl_offsets[i + 1]])) |g| return g;
        }
        return null;
    }

    pub fn draw(f: *const Font, p: *Pen, gid: u32) Error!void {
        var r: Run = .{ .f = f, .p = p, .subrs = f.subrs };
        if (f.cid and gid < f.fd_of.len) {
            const fd = f.fd_of[gid];
            if (fd < f.fd_subrs.len) r.subrs = f.fd_subrs[fd];
        }
        try r.glyph(gid, 0, 0);
    }
};

fn bias(n: u32) i32 {
    return if (n < 1240) 107 else if (n < 33900) 1131 else 32768;
}

/// The run of the charstring of one glyph.
const Run = struct {
    f: *const Font,
    p: *Pen,
    subrs: Index,
    s: [max_stack]f64 = undefined,
    n: usize = 0,
    stems: usize = 0,
    /// The width is past: the first operator that clears the stack ran.
    width: bool = false,
    ops: u32 = 0,
    /// The offset of an accent of seac.
    dx: f64 = 0,
    dy: f64 = 0,
    done: bool = false,
    /// True for the base glyph or the accent of a seac, which cannot be
    /// a seac.
    part: bool = false,

    fn glyph(r: *Run, gid: u32, dx: f64, dy: f64) Error!void {
        const cs = r.f.charstrings.get(gid) catch return error.BadFont;
        r.n = 0;
        r.stems = 0;
        r.width = false;
        r.done = false;
        r.dx = dx;
        r.dy = dy;
        r.p.x = dx;
        r.p.y = dy;
        try r.exec(cs, 0);
    }

    fn push(r: *Run, v: f64) Error!void {
        if (r.n >= max_stack) return error.BadFont;
        r.s[r.n] = v;
        r.n += 1;
    }

    /// Drops the width before the numbers of the first operator that
    /// clears the stack, when it has `extra` numbers too many.
    fn takeWidth(r: *Run, extra: bool) void {
        if (r.width) return;
        r.width = true;
        if (extra and r.n > 0) {
            std.mem.copyForwards(f64, r.s[0 .. r.n - 1], r.s[1..r.n]);
            r.n -= 1;
        }
    }

    fn rel(r: *Run, dx1: f64, dy1: f64, dx2: f64, dy2: f64, dx3: f64, dy3: f64) Error!void {
        const x1 = r.p.x + dx1;
        const y1 = r.p.y + dy1;
        const x2 = x1 + dx2;
        const y2 = y1 + dy2;
        try r.p.curve(x1, y1, x2, y2, x2 + dx3, y2 + dy3);
    }

    fn exec(r: *Run, cs: []const u8, depth: u8) Error!void {
        if (depth > max_subr_depth) return error.BadFont;
        var i: usize = 0;
        while (i < cs.len and !r.done) {
            r.ops += 1;
            r.p.ops += 1;
            if (r.ops > max_ops) return error.BadFont;
            const b = cs[i];
            i += 1;
            switch (b) {
                28 => {
                    const v: i16 = @bitCast(be16(cs, i) catch return error.BadFont);
                    i += 2;
                    try r.push(@floatFromInt(v));
                },
                32...246 => try r.push(@floatFromInt(@as(i32, b) - 139)),
                247...254 => {
                    if (i >= cs.len) return error.BadFont;
                    const b1: i32 = cs[i];
                    i += 1;
                    try r.push(@floatFromInt(if (b < 251) (@as(i32, b) - 247) * 256 + b1 + 108 else -(@as(i32, b) - 251) * 256 - b1 - 108));
                },
                255 => {
                    if (i + 4 > cs.len) return error.BadFont;
                    const v = std.mem.readInt(i32, cs[i..][0..4], .big);
                    i += 4;
                    try r.push(@as(f64, @floatFromInt(v)) / 65536.0);
                },
                1, 3, 18, 23 => {
                    r.takeWidth(r.n % 2 == 1);
                    r.stems += r.n / 2;
                    r.n = 0;
                },
                19, 20 => {
                    r.takeWidth(r.n % 2 == 1);
                    r.stems += r.n / 2;
                    r.n = 0;
                    i += (r.stems + 7) / 8;
                },
                21 => {
                    r.takeWidth(r.n > 2);
                    if (r.n < 2) return error.BadFont;
                    try r.p.move(r.p.x + r.s[0], r.p.y + r.s[1]);
                    r.n = 0;
                },
                22 => {
                    r.takeWidth(r.n > 1);
                    if (r.n < 1) return error.BadFont;
                    try r.p.move(r.p.x + r.s[0], r.p.y);
                    r.n = 0;
                },
                4 => {
                    r.takeWidth(r.n > 1);
                    if (r.n < 1) return error.BadFont;
                    try r.p.move(r.p.x, r.p.y + r.s[0]);
                    r.n = 0;
                },
                5 => {
                    var k: usize = 0;
                    while (k + 2 <= r.n) : (k += 2) try r.p.line(r.p.x + r.s[k], r.p.y + r.s[k + 1]);
                    r.n = 0;
                },
                6, 7 => {
                    var horiz = b == 6;
                    for (r.s[0..r.n]) |v| {
                        if (horiz) try r.p.line(r.p.x + v, r.p.y) else try r.p.line(r.p.x, r.p.y + v);
                        horiz = !horiz;
                    }
                    r.n = 0;
                },
                8 => {
                    var k: usize = 0;
                    while (k + 6 <= r.n) : (k += 6) try r.rel(r.s[k], r.s[k + 1], r.s[k + 2], r.s[k + 3], r.s[k + 4], r.s[k + 5]);
                    r.n = 0;
                },
                24 => {
                    var k: usize = 0;
                    while (k + 8 <= r.n) : (k += 6) try r.rel(r.s[k], r.s[k + 1], r.s[k + 2], r.s[k + 3], r.s[k + 4], r.s[k + 5]);
                    if (k + 2 <= r.n) try r.p.line(r.p.x + r.s[k], r.p.y + r.s[k + 1]);
                    r.n = 0;
                },
                25 => {
                    var k: usize = 0;
                    while (k + 8 <= r.n) : (k += 2) try r.p.line(r.p.x + r.s[k], r.p.y + r.s[k + 1]);
                    if (k + 6 <= r.n) try r.rel(r.s[k], r.s[k + 1], r.s[k + 2], r.s[k + 3], r.s[k + 4], r.s[k + 5]);
                    r.n = 0;
                },
                26 => {
                    var k: usize = 0;
                    var dx1: f64 = 0;
                    if (r.n % 2 == 1) {
                        dx1 = r.s[0];
                        k = 1;
                    }
                    while (k + 4 <= r.n) : (k += 4) {
                        try r.rel(dx1, r.s[k], r.s[k + 1], r.s[k + 2], 0, r.s[k + 3]);
                        dx1 = 0;
                    }
                    r.n = 0;
                },
                27 => {
                    var k: usize = 0;
                    var dy1: f64 = 0;
                    if (r.n % 2 == 1) {
                        dy1 = r.s[0];
                        k = 1;
                    }
                    while (k + 4 <= r.n) : (k += 4) {
                        try r.rel(r.s[k], dy1, r.s[k + 1], r.s[k + 2], r.s[k + 3], 0);
                        dy1 = 0;
                    }
                    r.n = 0;
                },
                30, 31 => {
                    var horiz = b == 31;
                    var k: usize = 0;
                    while (k + 4 <= r.n) {
                        const last: f64 = if (r.n - k == 5) r.s[k + 4] else 0;
                        if (horiz) {
                            try r.rel(r.s[k], 0, r.s[k + 1], r.s[k + 2], last, r.s[k + 3]);
                        } else {
                            try r.rel(0, r.s[k], r.s[k + 1], r.s[k + 2], r.s[k + 3], last);
                        }
                        k += if (r.n - k == 5) 5 else 4;
                        horiz = !horiz;
                    }
                    r.n = 0;
                },
                10, 29 => {
                    if (r.n < 1) return error.BadFont;
                    r.n -= 1;
                    const subrs = if (b == 10) r.subrs else r.f.gsubrs;
                    const idx = @as(f64, @floatFromInt(bias(subrs.count))) + r.s[r.n];
                    if (!(idx >= 0 and idx < @as(f64, @floatFromInt(subrs.count)))) return error.BadFont;
                    const sub = subrs.get(@intFromFloat(idx)) catch return error.BadFont;
                    try r.exec(sub, depth + 1);
                },
                11 => return,
                14 => {
                    r.takeWidth(r.n == 1 or r.n == 5);
                    try r.p.close();
                    if (r.n >= 4) try r.seac();
                    r.done = true;
                    return;
                },
                12 => {
                    if (i >= cs.len) return error.BadFont;
                    const e = cs[i];
                    i += 1;
                    try r.escape(e);
                },
                else => r.n = 0,
            }
        }
    }

    fn escape(r: *Run, e: u8) Error!void {
        const s = &r.s;
        switch (e) {
            35 => if (r.n >= 12) {
                try r.rel(s[0], s[1], s[2], s[3], s[4], s[5]);
                try r.rel(s[6], s[7], s[8], s[9], s[10], s[11]);
            },
            34 => if (r.n >= 7) {
                try r.rel(s[0], 0, s[1], s[2], s[3], 0);
                try r.rel(s[4], 0, s[5], -s[2], s[6], 0);
            },
            36 => if (r.n >= 9) {
                try r.rel(s[0], s[1], s[2], s[3], s[4], 0);
                try r.rel(s[5], 0, s[6], s[7], s[8], -(s[1] + s[3] + s[7]));
            },
            37 => if (r.n >= 11) {
                var dx: f64 = 0;
                var dy: f64 = 0;
                var k: usize = 0;
                while (k < 10) : (k += 2) {
                    dx += s[k];
                    dy += s[k + 1];
                }
                try r.rel(s[0], s[1], s[2], s[3], s[4], s[5]);
                if (@abs(dx) > @abs(dy)) {
                    try r.rel(s[6], s[7], s[8], s[9], s[10], -dy);
                } else {
                    try r.rel(s[6], s[7], s[8], s[9], -dx, s[10]);
                }
            },
            9 => if (r.n >= 1) {
                s[r.n - 1] = @abs(s[r.n - 1]);
                return;
            },
            10, 11, 24 => if (r.n >= 2) {
                const x = s[r.n - 2];
                const y = s[r.n - 1];
                s[r.n - 2] = switch (e) {
                    10 => x + y,
                    11 => x - y,
                    else => x * y,
                };
                r.n -= 1;
                return;
            },
            12 => if (r.n >= 2) {
                const y = s[r.n - 1];
                s[r.n - 2] = if (y == 0) 0 else s[r.n - 2] / y;
                r.n -= 1;
                return;
            },
            14 => if (r.n >= 1) {
                s[r.n - 1] = -s[r.n - 1];
                return;
            },
            18 => if (r.n >= 1) {
                r.n -= 1;
                return;
            },
            27 => if (r.n >= 1) {
                try r.push(s[r.n - 1]);
                return;
            },
            28 => if (r.n >= 2) {
                std.mem.swap(f64, &s[r.n - 1], &s[r.n - 2]);
                return;
            },
            else => {},
        }
        r.n = 0;
    }

    /// `endchar` with adx ady bchar achar: the base glyph, then the accent
    /// moved by (adx, ady).
    fn seac(r: *Run) Error!void {
        if (r.part) return error.BadFont;
        const s = r.s[r.n - 4 .. r.n];
        const adx = s[0];
        const ady = s[1];
        if (!(s[2] >= 0 and s[2] < 256 and s[3] >= 0 and s[3] < 256)) return error.BadFont;
        const base = r.f.stdGid(@intFromFloat(s[2])) orelse return;
        const accent = r.f.stdGid(@intFromFloat(s[3])) orelse return;
        const x0 = r.dx;
        const y0 = r.dy;
        var sub: Run = .{ .f = r.f, .p = r.p, .subrs = r.subrs, .ops = r.ops, .part = true };
        try sub.glyph(base, x0, y0);
        try r.p.close();
        try sub.glyph(accent, x0 + adx, y0 + ady);
        try r.p.close();
    }
};

/// A small CFF font for the tests: glyph 1 is "A", a square from (0, 0)
/// to (500, 500) of a local subroutine, a line, and a curve.
pub fn testCff(a: std.mem.Allocator) ![]u8 {
    // A width of 600, a move to (0, 0), a line to (100, 0), the subroutine,
    // a curve, and endchar. 600 is 247 + (600 - 108) / 256.
    const z = 139;
    return testCffOf(a, &.{ 248, 236, z, z, 21, z + 100, z, 5, z - 107, 10, z, z + 50, z - 50, z + 50, z - 50, z, 8, 14 });
}

/// `testCff` with the charstring `glyph` for glyph 1.
pub fn testCffOf(a: std.mem.Allocator, glyph: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    const T = struct {
        fn int29(l: *std.ArrayList(u8), al: std.mem.Allocator, v: i32) !void {
            var b: [5]u8 = undefined;
            b[0] = 29;
            std.mem.writeInt(i32, b[1..5], v, .big);
            try l.appendSlice(al, &b);
        }
        fn index(l: *std.ArrayList(u8), al: std.mem.Allocator, items: []const []const u8) !void {
            var b: [2]u8 = undefined;
            std.mem.writeInt(u16, &b, @intCast(items.len), .big);
            try l.appendSlice(al, &b);
            if (items.len == 0) return;
            try l.append(al, 2);
            var o: u16 = 1;
            for (0..items.len + 1) |i| {
                std.mem.writeInt(u16, &b, o, .big);
                try l.appendSlice(al, &b);
                if (i < items.len) o += @intCast(items[i].len);
            }
            for (items) |it| try l.appendSlice(al, it);
        }
    };
    // Numbers of one byte: v + 139.
    const n = struct {
        fn b(v: i32) u8 {
            return @intCast(v + 139);
        }
    }.b;
    // The local subroutine 0 (index -107 with the bias of 107): a line up.
    const subr = [_]u8{ n(0), n(100), 5, 11 };
    const notdef = [_]u8{14};
    try out.appendSlice(a, &.{ 1, 0, 4, 1 });
    try T.index(&out, a, &.{"T"});
    // The top DICT: charset, CharStrings, and Private, each with an
    // offset of 5 bytes, so its size is known first.
    const top_len = 5 + 1 + 5 + 1 + 5 + 5 + 1;
    const top_at = out.items.len;
    const after_top = top_at + 2 + 1 + 4 + top_len;
    const strings_at = after_top;
    const gsubrs_at = strings_at + 2;
    const charset_at = gsubrs_at + 2;
    const cs_at = charset_at + 3;
    const cs_len = 2 + 1 + 3 * 2 + notdef.len + glyph.len;
    const priv_at = cs_at + cs_len;
    const priv_len = 5 + 1;
    var top: std.ArrayList(u8) = .empty;
    try T.int29(&top, a, @intCast(charset_at));
    try top.append(a, 15);
    try T.int29(&top, a, @intCast(cs_at));
    try top.append(a, 17);
    try T.int29(&top, a, priv_len);
    try T.int29(&top, a, @intCast(priv_at));
    try top.append(a, 18);
    try T.index(&out, a, &.{top.items});
    try T.index(&out, a, &.{});
    try T.index(&out, a, &.{});
    // The charset of format 0: glyph 1 is SID 34, "A".
    try out.appendSlice(a, &.{ 0, 0, 34 });
    try T.index(&out, a, &.{ &notdef, glyph });
    var priv: std.ArrayList(u8) = .empty;
    try T.int29(&priv, a, priv_len);
    try priv.append(a, 19);
    try out.appendSlice(a, priv.items);
    try T.index(&out, a, &.{&subr});
    return out.items;
}

test "CFF: the standard strings, the charset, a subroutine, the width, and a curve" {
    try std.testing.expectEqualStrings("A", std_strings[34]);
    try std.testing.expectEqualStrings("zcaron", std_strings[228]);
    try std.testing.expectEqualStrings("Semibold", std_strings[390]);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try testCff(a);
    const f = Font.init(a, data) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(?u32, 1), f.gidOfName("A"));
    try std.testing.expectEqual(@as(?u32, null), f.gidOfName("B"));
    // 'A' of the standard encoding.
    try std.testing.expectEqual(@as(?u32, 1), f.gidOfCode('A'));
    var p: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try f.draw(&p, 1);
    const segs = p.out.items;
    try std.testing.expectEqual(@as(usize, 5), segs.len);
    try std.testing.expectEqual([2]f64{ 0, 0 }, segs[0].move);
    try std.testing.expectEqual([2]f64{ 100, 0 }, segs[1].line);
    try std.testing.expectEqual([2]f64{ 100, 100 }, segs[2].line);
    try std.testing.expectEqual([6]f64{ 100, 150, 50, 200, 0, 200 }, segs[3].curve);
    try std.testing.expect(segs[4] == .close);
    // A cut font gives no font.
    try std.testing.expect(Font.init(a, data[0..20]) == null);
}

test "CFF: a seac of a seac is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 0 0 65 65 endchar: the glyph "A" from itself.
    const z = 139;
    const f = Font.init(a, try testCffOf(a, &.{ z, z, z + 65, z + 65, 14 })) orelse return error.TestUnexpectedResult;
    var p: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try std.testing.expectError(error.BadFont, f.draw(&p, 1));
}
