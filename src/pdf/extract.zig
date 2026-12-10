//! The text of a page (ISO 32000-2, 9.4): the interpreter of the text
//! operators of the content, with the graphics state, form XObjects,
//! and `/ActualText`, gives each glyph with its Unicode and its box. The
//! glyphs then make words, the words lines, and the lines the text.
//!
//! The boxes are in the default user space of the page, as `pageinfo`
//! gives the boxes of the page: points, from the lower-left corner.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const content = @import("content.zig");
const fonts = @import("fonts.zig");
const text = @import("text.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;
const Dict = obj.Dict;

pub const Error = error{ OutOfMemory, TooLarge };

/// The most operators of a page, forms included, and the most glyphs.
pub const max_ops = 1 << 23;
pub const max_chars = 1 << 21;
const max_form_depth = 12;
const max_q = 256;

pub const Char = struct {
    text: []const u21,
    box: [4]f64,
    font: []const u8,
    size: f64,
    color: [3]f32,
    /// The direction of the text: 0 left to right, 1 up, 2 right to
    /// left (upside down), 3 down.
    dir: u2,
    /// The place of the glyph along its line, and of its baseline, in
    /// the frame of its direction.
    a0: f64,
    a1: f64,
    base: f64,
};

pub const Word = struct {
    first: usize,
    /// One past the last char.
    end: usize,
    box: [4]f64,
};

pub const Line = struct {
    first: usize,
    /// One past the last word.
    end: usize,
    box: [4]f64,
    /// A blank line comes before this line: a new block.
    block: bool,
};

pub const Page = struct {
    chars: []Char,
    words: []Word,
    lines: []Line,
};

const M = [6]f64;
const identity: M = .{ 1, 0, 0, 1, 0, 0 };

fn mul(m: M, n: M) M {
    return .{
        m[0] * n[0] + m[1] * n[2],        m[0] * n[1] + m[1] * n[3],
        m[2] * n[0] + m[3] * n[2],        m[2] * n[1] + m[3] * n[3],
        m[4] * n[0] + m[5] * n[2] + n[4], m[4] * n[1] + m[5] * n[3] + n[5],
    };
}

fn apply(m: M, x: f64, y: f64) [2]f64 {
    return .{ x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5] };
}

fn finite(m: M) bool {
    for (m) |v| if (!std.math.isFinite(v) or @abs(v) > 1e9) return false;
    return true;
}

const Gs = struct {
    ctm: M = identity,
    fill: [3]f32 = .{ 0, 0, 0 },
    font: ?*fonts.Font = null,
    size: f64 = 0,
    tc: f64 = 0,
    tw: f64 = 0,
    th: f64 = 1,
    tl: f64 = 0,
    rise: f64 = 0,
};

const Ctx = struct {
    d: *Document,
    a: std.mem.Allocator,
    chars: std.ArrayList(Char) = .empty,
    ops: usize = 0,
    /// The fonts read, by the number of their dictionary.
    font_cache: *std.AutoHashMapUnmanaged(u32, *fonts.Font),
    /// The forms that are being run, against loops.
    forms: std.ArrayList(u32) = .empty,
    /// Open marked content with `/ActualText`: the first char of each.
    actual: std.ArrayList(struct { first: usize, text: ?[]const u8, depth: usize }) = .empty,
    marked_depth: usize = 0,
};

fn num(o: Object) f64 {
    return o.number() orelse 0;
}

fn nums(args: []const Object, comptime n: usize) ?[n]f64 {
    if (args.len < n) return null;
    var out: [n]f64 = undefined;
    for (args[args.len - n ..], &out) |a, *o| o.* = a.number() orelse return null;
    return out;
}

fn color(args: []const Object) ?[3]f32 {
    var v: [4]f32 = undefined;
    var n: usize = 0;
    for (args) |a| {
        if (a.number()) |x| {
            if (n < 4) v[n] = @floatCast(std.math.clamp(x, 0, 1));
            n += 1;
        }
    }
    return switch (n) {
        1 => .{ v[0], v[0], v[0] },
        3 => .{ v[0], v[1], v[2] },
        4 => .{ (1 - v[0]) * (1 - v[3]), (1 - v[1]) * (1 - v[3]), (1 - v[2]) * (1 - v[3]) },
        else => null,
    };
}

fn resource(c: *Ctx, res: ?Dict, kind: []const u8, name: []const u8) ?Object {
    const r = res orelse return null;
    const sub = c.d.resolve(r.get(kind) orelse return null);
    if (sub != .dict) return null;
    return sub.dict.get(name);
}

fn fontOf(c: *Ctx, res: ?Dict, name: []const u8) ?*fonts.Font {
    const fo = resource(c, res, "Font", name) orelse return null;
    if (fo == .ref) if (c.font_cache.get(fo.ref.num)) |f| return f;
    const fd = c.d.resolve(fo);
    if (fd != .dict) return null;
    const f = fonts.load(c.d, c.a, fd.dict) catch return null;
    if (fo == .ref) c.font_cache.put(c.a, fo.ref.num, f) catch {};
    return f;
}

/// Runs a content stream for its text.
fn run(c: *Ctx, data: []const u8, res: ?Dict, gs0: Gs, depth: usize) Error!void {
    var stack: std.ArrayList(Gs) = .empty;
    var gs = gs0;
    var tm: M = identity;
    var tlm: M = identity;
    var r = content.Reader.init(c.a, data);
    while (r.next()) |op| {
        c.ops += 1;
        if (c.ops > max_ops) return;
        const n = op.name;
        const args = op.args;
        if (n.len == 0) continue;
        switch (n[0]) {
            'q' => if (n.len == 1 and stack.items.len < max_q) try stack.append(c.a, gs),
            'Q' => if (n.len == 1) {
                if (stack.pop()) |g| gs = g;
            },
            'c' => if (std.mem.eql(u8, n, "cm")) {
                if (nums(args, 6)) |m| {
                    const nc = mul(m, gs.ctm);
                    if (finite(nc)) gs.ctm = nc;
                }
            } else if (std.mem.eql(u8, n, "cs")) {
                gs.fill = .{ 0, 0, 0 };
            },
            'g', 'k' => if (n.len == 1) {
                if (color(args)) |col| gs.fill = col;
            },
            'r' => if (std.mem.eql(u8, n, "rg")) {
                if (color(args)) |col| gs.fill = col;
            },
            's' => if (std.mem.eql(u8, n, "sc") or std.mem.eql(u8, n, "scn")) {
                if (color(args)) |col| gs.fill = col;
            },
            'B' => if (std.mem.eql(u8, n, "BT")) {
                tm = identity;
                tlm = identity;
            } else if (std.mem.eql(u8, n, "BDC")) {
                c.marked_depth += 1;
                var at: ?[]const u8 = null;
                if (args.len >= 2) {
                    var props = args[1];
                    if (props == .name) props = resource(c, res, "Properties", props.name) orelse Object.null;
                    props = c.d.resolve(props);
                    if (props == .dict) if (props.dict.get("ActualText")) |s| {
                        const sv = c.d.resolve(s);
                        if (sv == .string) at = text.decode(c.a, sv.string) catch null;
                    };
                }
                if (at != null) try c.actual.append(c.a, .{ .first = c.chars.items.len, .text = at, .depth = c.marked_depth });
            } else if (std.mem.eql(u8, n, "BMC")) {
                c.marked_depth += 1;
            },
            'E' => if (std.mem.eql(u8, n, "EMC")) {
                if (c.actual.items.len > 0 and c.actual.items[c.actual.items.len - 1].depth == c.marked_depth) {
                    const m = c.actual.pop().?;
                    try actualText(c, m.first, m.text.?);
                }
                if (c.marked_depth > 0) c.marked_depth -= 1;
            },
            'T' => {
                if (n.len != 2) continue;
                switch (n[1]) {
                    'f' => if (args.len >= 2 and args[args.len - 2] == .name) {
                        gs.font = fontOf(c, res, args[args.len - 2].name);
                        gs.size = num(args[args.len - 1]);
                    },
                    'c' => if (nums(args, 1)) |v| {
                        gs.tc = v[0];
                    },
                    'w' => if (nums(args, 1)) |v| {
                        gs.tw = v[0];
                    },
                    'z' => if (nums(args, 1)) |v| {
                        gs.th = v[0] / 100;
                    },
                    'L' => if (nums(args, 1)) |v| {
                        gs.tl = v[0];
                    },
                    's' => if (nums(args, 1)) |v| {
                        gs.rise = v[0];
                    },
                    'd', 'D' => if (nums(args, 2)) |v| {
                        if (n[1] == 'D') gs.tl = -v[1];
                        tlm = mul(.{ 1, 0, 0, 1, v[0], v[1] }, tlm);
                        tm = tlm;
                    },
                    'm' => if (nums(args, 6)) |m| {
                        if (finite(m)) {
                            tlm = m;
                            tm = m;
                        }
                    },
                    '*' => {
                        tlm = mul(.{ 1, 0, 0, 1, 0, -gs.tl }, tlm);
                        tm = tlm;
                    },
                    'j' => if (args.len >= 1 and args[args.len - 1] == .string) {
                        try show(c, &gs, &tm, args[args.len - 1].string);
                    },
                    'J' => if (args.len >= 1 and args[args.len - 1] == .array) {
                        for (args[args.len - 1].array) |item| switch (item) {
                            .string => |s| try show(c, &gs, &tm, s),
                            .int, .real => tm = mul(.{ 1, 0, 0, 1, -num(item) / 1000 * gs.size * gs.th, 0 }, tm),
                            else => {},
                        };
                    },
                    else => {},
                }
            },
            '\'', '"' => if (n.len == 1) {
                if (n[0] == '"') if (args.len >= 3) {
                    gs.tw = num(args[args.len - 3]);
                    gs.tc = num(args[args.len - 2]);
                };
                tlm = mul(.{ 1, 0, 0, 1, 0, -gs.tl }, tlm);
                tm = tlm;
                if (args.len >= 1 and args[args.len - 1] == .string) try show(c, &gs, &tm, args[args.len - 1].string);
            },
            'D' => if (std.mem.eql(u8, n, "Do") and args.len >= 1 and args[args.len - 1] == .name) {
                try form(c, res, gs, args[args.len - 1].name, depth);
            },
            else => {},
        }
    }
}

/// `Do` of a form XObject: its content with its matrix and resources.
fn form(c: *Ctx, res: ?Dict, gs: Gs, name: []const u8, depth: usize) Error!void {
    if (depth >= max_form_depth) return;
    const fo = resource(c, res, "XObject", name) orelse return;
    if (fo == .ref) {
        for (c.forms.items) |n| if (n == fo.ref.num) return;
    }
    const x = c.d.resolve(fo);
    if (x != .stream) return;
    const st = c.d.resolve(x.stream.dict.get("Subtype") orelse Object.null);
    if (!st.isName("Form")) return;
    const data = c.d.streamDataIn(c.a, x.stream) catch return;
    var g = gs;
    const mo = c.d.resolve(x.stream.dict.get("Matrix") orelse Object.null);
    if (mo == .array and mo.array.len == 6) {
        var m: M = undefined;
        for (mo.array, &m) |v, *o| o.* = c.d.resolve(v).number() orelse 0;
        const nc = mul(m, g.ctm);
        if (finite(nc)) g.ctm = nc;
    }
    const fr = c.d.resolve(x.stream.dict.get("Resources") orelse Object.null);
    try c.forms.append(c.a, if (fo == .ref) fo.ref.num else std.math.maxInt(u32));
    defer _ = c.forms.pop();
    try run(c, data, if (fr == .dict) fr.dict else res, g, depth + 1);
}

/// Puts the text of `/ActualText` on the chars from `first`: the first
/// one has it, and the others have none.
fn actualText(c: *Ctx, first: usize, s: []const u8) Error!void {
    if (first >= c.chars.items.len) return;
    var cps: std.ArrayList(u21) = .empty;
    var view = std.unicode.Utf8View.init(s) catch return;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| try cps.append(c.a, cp);
    c.chars.items[first].text = cps.items;
    for (c.chars.items[first + 1 ..]) |*ch| ch.text = &.{};
}

/// The glyphs of a string.
fn show(c: *Ctx, gs: *Gs, tm: *M, s: []const u8) Error!void {
    const f = gs.font orelse return;
    var i: usize = 0;
    while (i < s.len) {
        const g = f.next(s[i..]);
        i += g.len;
        const trm = mul(.{ gs.size * gs.th, 0, 0, gs.size, 0, gs.rise }, mul(tm.*, gs.ctm));
        // A ligature of Latin is its letters, for search and copy.
        const gtext: []const u21 = if (g.text.len == 1) switch (g.text[0]) {
            0xFB00 => &.{ 'f', 'f' },
            0xFB01 => &.{ 'f', 'i' },
            0xFB02 => &.{ 'f', 'l' },
            0xFB03 => &.{ 'f', 'f', 'i' },
            0xFB04 => &.{ 'f', 'f', 'l' },
            0xFB05, 0xFB06 => &.{ 's', 't' },
            else => g.text,
        } else g.text;
        if (gtext.len > 0 and c.chars.items.len < max_chars and finite(trm)) {
            const w = if (g.width > 0) g.width else 0.5;
            const pts = [4][2]f64{ apply(trm, 0, f.descent), apply(trm, w, f.descent), apply(trm, 0, f.ascent), apply(trm, w, f.ascent) };
            var box: [4]f64 = .{ pts[0][0], pts[0][1], pts[0][0], pts[0][1] };
            for (pts[1..]) |p| {
                box[0] = @min(box[0], p[0]);
                box[1] = @min(box[1], p[1]);
                box[2] = @max(box[2], p[0]);
                box[3] = @max(box[3], p[1]);
            }
            // The direction from the x axis of the glyph.
            const ang = std.math.atan2(trm[1], trm[0]);
            const q: i64 = @intFromFloat(@round(ang / (std.math.pi / 2.0)));
            const dir: u2 = @intCast(@mod(q, 4));
            const o = apply(trm, 0, 0);
            const e = apply(trm, w, 0);
            const frame = struct {
                fn along(dd: u2, p: [2]f64) f64 {
                    return switch (dd) {
                        0 => p[0],
                        1 => p[1],
                        2 => -p[0],
                        3 => -p[1],
                    };
                }
                fn across(dd: u2, p: [2]f64) f64 {
                    return switch (dd) {
                        0 => p[1],
                        1 => -p[0],
                        2 => -p[1],
                        3 => p[0],
                    };
                }
            };
            const size = @sqrt(trm[2] * trm[2] + trm[3] * trm[3]);
            try c.chars.append(c.a, .{
                .text = try c.a.dupe(u21, gtext),
                .box = box,
                .font = f.name,
                .size = if (size > 0) size else 1,
                .color = gs.fill,
                .dir = dir,
                .a0 = frame.along(dir, o),
                .a1 = frame.along(dir, e),
                .base = frame.across(dir, o),
            });
        }
        // The advance (9.4.4).
        if (f.vertical) {
            tm.* = mul(.{ 1, 0, 0, 1, 0, -(gs.size + gs.tc + (if (g.space) gs.tw else 0)) }, tm.*);
        } else {
            const tx = (g.width * gs.size + gs.tc + (if (g.space) gs.tw else 0)) * gs.th;
            tm.* = mul(.{ 1, 0, 0, 1, tx, 0 }, tm.*);
        }
    }
}

fn isSpace(ch: Char) bool {
    if (ch.text.len != 1) return false;
    return switch (ch.text[0]) {
        ' ', '\t', '\n', '\r', 0xA0, 0x2000...0x200B, 0x3000 => true,
        else => false,
    };
}

fn unite(b: *[4]f64, o: [4]f64) void {
    b[0] = @min(b[0], o[0]);
    b[1] = @min(b[1], o[1]);
    b[2] = @max(b[2], o[2]);
    b[3] = @max(b[3], o[3]);
}

/// The words and lines of the chars.
pub fn layout(a: std.mem.Allocator, chars: []Char) Error!Page {
    var words: std.ArrayList(Word) = .empty;
    var cur: ?Word = null;
    var prev: ?*const Char = null;
    for (chars, 0..) |*ch, i| {
        // A space that the next glyph covers past its middle is no gap:
        // the text backed up over it. It joins the word with no text.
        if (isSpace(ch.*) and cur != null and i + 1 < chars.len) {
            const nx = chars[i + 1];
            if (!isSpace(nx) and nx.text.len > 0 and nx.dir == ch.dir and @abs(nx.base - ch.base) <= 0.1 * ch.size and nx.a0 < (ch.a0 + ch.a1) / 2) {
                ch.text = &.{};
            }
        }
        if (isSpace(ch.*) or ch.text.len == 0) {
            // A space ends a word. A char with no text (the rest of an
            // /ActualText) joins its word.
            if (ch.text.len == 0) {
                if (cur) |*w| {
                    w.end = i + 1;
                    continue;
                }
            }
            if (cur) |w| try words.append(a, w);
            cur = null;
            prev = null;
            continue;
        }
        var brk = cur == null;
        if (prev) |p| {
            const sz = @max(ch.size, p.size);
            const gap = ch.a0 - p.a1;
            if (ch.dir != p.dir or @abs(ch.base - p.base) > 0.5 * sz or gap > 0.15 * sz or gap < -0.6 * sz) brk = true;
        }
        if (brk) {
            if (cur) |w| try words.append(a, w);
            cur = .{ .first = i, .end = i + 1, .box = ch.box };
        } else {
            cur.?.end = i + 1;
            unite(&cur.?.box, ch.box);
        }
        prev = ch;
    }
    if (cur) |w| try words.append(a, w);

    // Lines: the next word on the same baseline and after the last.
    var lines: std.ArrayList(Line) = .empty;
    for (words.items, 0..) |w, i| {
        const c0 = chars[w.first];
        if (lines.items.len > 0) {
            const l = &lines.items[lines.items.len - 1];
            const lw = words.items[i - 1];
            const lc = chars[lw.end - 1];
            const sz = @max(c0.size, lc.size);
            if (c0.dir == lc.dir and @abs(c0.base - lc.base) <= 0.5 * sz and c0.a0 >= lc.a1 - 0.6 * sz and c0.a0 - lc.a1 < 8 * sz) {
                l.end = i + 1;
                unite(&l.box, w.box);
                continue;
            }
        }
        var block = false;
        if (lines.items.len > 0) {
            const lw = words.items[i - 1];
            const lc = chars[lw.first];
            const sz = @max(c0.size, lc.size);
            // A new block: another direction, or a gap of more than a
            // line and a half, or a line above the last one.
            const drop = lc.base - c0.base;
            block = c0.dir != lc.dir or drop > 2.0 * sz or drop < -0.5 * sz;
        }
        try lines.append(a, .{ .first = i, .end = i + 1, .box = w.box, .block = block });
    }
    return .{ .chars = chars, .words = words.items, .lines = lines.items };
}

/// The content of a page as one stream: its parts with a space between.
fn pageContent(d: *Document, a: std.mem.Allocator, pd: Dict) Error![]const u8 {
    const co = d.resolve(pd.get("Contents") orelse return "");
    switch (co) {
        .stream => |s| return d.streamDataIn(a, s) catch "",
        .array => |arr| {
            var out: std.ArrayList(u8) = .empty;
            for (arr) |part| {
                const p = d.resolve(part);
                if (p != .stream) continue;
                const data = d.streamDataIn(a, p.stream) catch continue;
                if (out.items.len + data.len > d.opts.max_stream) return error.TooLarge;
                try out.appendSlice(a, data);
                try out.append(a, '\n');
            }
            return out.items;
        },
        else => return "",
    }
}

/// The appearances of the annotations of a page that a viewer shows:
/// the normal appearance of each one, as a form on its `/Rect`
/// (12.5.5). Hidden annotations and pop-ups have none.
fn annotations(c: *Ctx, pd: Dict) Error!void {
    const d = c.d;
    const ao = d.resolve(pd.get("Annots") orelse return);
    if (ao != .array) return;
    for (ao.array[0..@min(ao.array.len, 4096)]) |aref| {
        const an = d.resolve(aref);
        if (an != .dict) continue;
        const ad = an.dict;
        const flags = d.resolve(ad.get("F") orelse Object.null).integer() orelse 0;
        if (flags & 2 != 0) continue;
        if (d.resolve(ad.get("Subtype") orelse Object.null).isName("Popup")) continue;
        const ap = d.resolve(ad.get("AP") orelse continue);
        if (ap != .dict) continue;
        var n = d.resolve(ap.dict.get("N") orelse continue);
        // An appearance by state: the one of /AS.
        if (n == .dict) {
            const as = d.resolve(ad.get("AS") orelse continue);
            if (as != .name) continue;
            n = d.resolve(n.dict.get(as.name) orelse continue);
        }
        if (n != .stream) continue;
        const ro = d.resolve(ad.get("Rect") orelse continue);
        if (ro != .array or ro.array.len != 4) continue;
        var rect: [4]f64 = undefined;
        for (ro.array, &rect) |v, *o| o.* = d.resolve(v).number() orelse 0;
        const sd = n.stream.dict;
        var m: M = identity;
        const mo = d.resolve(sd.get("Matrix") orelse Object.null);
        if (mo == .array and mo.array.len == 6) for (mo.array, &m) |v, *o| {
            o.* = d.resolve(v).number() orelse 0;
        };
        var bbox: [4]f64 = .{ 0, 0, 1, 1 };
        const bo = d.resolve(sd.get("BBox") orelse Object.null);
        if (bo == .array and bo.array.len == 4) for (bo.array, &bbox) |v, *o| {
            o.* = d.resolve(v).number() orelse 0;
        };
        // The box of the form in its matrix, mapped onto the rectangle.
        const pts = [4][2]f64{ apply(m, bbox[0], bbox[1]), apply(m, bbox[2], bbox[1]), apply(m, bbox[0], bbox[3]), apply(m, bbox[2], bbox[3]) };
        var tb: [4]f64 = .{ pts[0][0], pts[0][1], pts[0][0], pts[0][1] };
        for (pts[1..]) |p| unite(&tb, .{ p[0], p[1], p[0], p[1] });
        const tw = tb[2] - tb[0];
        const th = tb[3] - tb[1];
        if (tw == 0 or th == 0) continue;
        const sx = (@max(rect[0], rect[2]) - @min(rect[0], rect[2])) / tw;
        const sy = (@max(rect[1], rect[3]) - @min(rect[1], rect[3])) / th;
        const fit: M = .{ sx, 0, 0, sy, @min(rect[0], rect[2]) - tb[0] * sx, @min(rect[1], rect[3]) - tb[1] * sy };
        const ctm = mul(m, fit);
        if (!finite(ctm)) continue;
        const data = d.streamDataIn(c.a, n.stream) catch continue;
        const fr = d.resolve(sd.get("Resources") orelse Object.null);
        // The form's own matrix is in `ctm` already.
        try run(c, data, if (fr == .dict) fr.dict else null, .{ .ctm = ctm }, 1);
    }
}

/// The text of the page `index` (from 0), with the appearances of its
/// annotations when `annots` is set. The allocator holds the result,
/// and the cache keeps the fonts for the next pages.
pub fn page(d: *Document, a: std.mem.Allocator, index: usize, cache: *std.AutoHashMapUnmanaged(u32, *fonts.Font)) Error!Page {
    return pageWith(d, a, index, cache, true);
}

pub fn pageWith(d: *Document, a: std.mem.Allocator, index: usize, cache: *std.AutoHashMapUnmanaged(u32, *fonts.Font), annots: bool) Error!Page {
    const pages = d.pageList() catch return .{ .chars = &.{}, .words = &.{}, .lines = &.{} };
    if (index >= pages.len) return .{ .chars = &.{}, .words = &.{}, .lines = &.{} };
    const p = pages[index];
    var c: Ctx = .{ .d = d, .a = a, .font_cache = cache };
    const data = try pageContent(d, a, p.dict);
    const ro = if (p.resources) |r| d.resolve(r) else Object.null;
    try run(&c, data, if (ro == .dict) ro.dict else null, .{}, 0);
    if (annots) try annotations(&c, p.dict);
    // Marked content with no end.
    while (c.actual.pop()) |m| try actualText(&c, m.first, m.text.?);
    return layout(a, c.chars.items);
}

/// The UTF-8 of chars.
pub fn charsText(a: std.mem.Allocator, out: *std.ArrayList(u8), chars: []const Char) !void {
    for (chars) |ch| for (ch.text) |cp| {
        var b: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &b) catch std.unicode.utf8Encode(0xFFFD, &b) catch unreachable;
        try out.appendSlice(a, b[0..n]);
    };
}

/// The text of a page: its lines, one on each line, with a blank line
/// between blocks and a space between words. `map` gets, for each code
/// point of the text, the index of its char, or none for a space or a
/// line end that the layout adds. A word broken by a hyphen at the end
/// of a line, with a small letter on the next line of its block, is
/// whole, with no hyphen.
pub fn pageText(a: std.mem.Allocator, pg: Page, map: ?*std.ArrayList(u32)) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    const none = std.math.maxInt(u32);
    var joined = false;
    for (pg.lines, 0..) |l, li| {
        const join = joins(pg, li);
        if (li > 0 and !joined) {
            try out.append(a, '\n');
            if (map) |m| try m.append(a, none);
            if (l.block) {
                try out.append(a, '\n');
                if (map) |m| try m.append(a, none);
            }
        }
        for (pg.words[l.first..l.end], 0..) |w, wi| {
            if (wi > 0) {
                try out.append(a, ' ');
                if (map) |m| try m.append(a, none);
            }
            const last = join and wi == l.end - l.first - 1;
            for (pg.chars[w.first..w.end], w.first..) |ch, ci| {
                if (last and ci == w.end - 1) break;
                for (ch.text) |cp| {
                    var b: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &b) catch std.unicode.utf8Encode(0xFFFD, &b) catch unreachable;
                    try out.appendSlice(a, b[0..n]);
                    if (map) |m| try m.append(a, @intCast(ci));
                }
            }
        }
        joined = join;
    }
    return out.items;
}

/// Whether the line `li` ends with a hyphen that joins its last word to
/// the first of the next line.
fn joins(pg: Page, li: usize) bool {
    if (li + 1 >= pg.lines.len) return false;
    const l = pg.lines[li];
    const nl = pg.lines[li + 1];
    if (nl.block) return false;
    const w = pg.words[l.end - 1];
    if (w.end - w.first < 2) return false;
    const hy = pg.chars[w.end - 1].text;
    if (hy.len != 1 or (hy[0] != '-' and hy[0] != 0xAD and hy[0] != 0x2010)) return false;
    const before = pg.chars[w.end - 2].text;
    if (before.len == 0 or !isLetter(before[before.len - 1])) return false;
    const next = pg.chars[pg.words[nl.first].first].text;
    return next.len > 0 and isLower(next[0]);
}

fn isLetter(c: u21) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= 0xC0 and c <= 0x24F and c != 0xD7 and c != 0xF7);
}

fn isLower(c: u21) bool {
    return (c >= 'a' and c <= 'z') or (c >= 0xDF and c <= 0xFF and c != 0xF7);
}

const t = std.testing;

fn testPdf(a: std.mem.Allocator, body: []const u8) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "%PDF-1.7\n");
    var offs: [6]usize = undefined;
    offs[1] = b.items.len;
    try b.appendSlice(a, "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n");
    offs[2] = b.items.len;
    try b.appendSlice(a, "2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n");
    offs[3] = b.items.len;
    try b.appendSlice(a, "3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> /XObject << /X1 6 0 R >> >> >> endobj\n");
    offs[4] = b.items.len;
    try b.print(a, "4 0 obj << /Length {d} >> stream\n{s}\nendstream endobj\n", .{ body.len, body });
    offs[5] = b.items.len;
    try b.appendSlice(a, "5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Differences [1 /f_i /eacute] >> >> endobj\n");
    const off6 = b.items.len;
    const form_src = "BT /F1 10 Tf 0 0 Td (in a form) Tj ET";
    try b.print(a, "6 0 obj << /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Matrix [1 0 0 1 50 50] /Length {d} >> stream\n{s}\nendstream endobj\n", .{ form_src.len, form_src });
    const xref = b.items.len;
    try b.appendSlice(a, "xref\n0 7\n0000000000 65535 f \n");
    for (1..6) |i| try b.print(a, "{d:0>10} 00000 n \n", .{offs[i]});
    try b.print(a, "{d:0>10} 00000 n \n", .{off6});
    try b.print(a, "trailer << /Size 7 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{xref});
    return b.items;
}

fn pageOf(a: std.mem.Allocator, body: []const u8) !struct { d: *Document, text: []u8, pg: Page } {
    const d = try Document.open(t.allocator, try testPdf(a, body), .{});
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const pg = try page(d, d.arena(), 0, &cache);
    return .{ .d = d, .text = try pageText(a, pg, null), .pg = pg };
}

test "words, lines, kerning, a form, Differences, and the boxes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try pageOf(a, "BT /F1 12 Tf 10 200 Td (Hello) Tj ( world) Tj 0 -14 Td [(Ke) 120 (rn) -2000 (gap)] TJ T* 0 -30 Td (\x01ne caf\x02 ex-) Tj 0 -14 Td [(ample, Copy) ( ) 260 (right) ( A-) ] TJ 0 -14 Td (B) Tj ET /X1 Do");
    defer r.d.deinit();
    try t.expectEqualStrings("Hello world\nKern gap\n\nfine café example, Copyright A-\nB\n\nin a form", r.text);
    // "Hello" from x 10, 12 points of Helvetica: H 0.722 e 0.556 l 0.222 l 0.222 o 0.556.
    const w0 = r.pg.words[0];
    try t.expectApproxEqAbs(@as(f64, 10), w0.box[0], 1e-6);
    try t.expectApproxEqAbs(@as(f64, 10 + 12 * 2.278), w0.box[2], 1e-6);
    try t.expectApproxEqAbs(@as(f64, 200 + 12 * 0.718), w0.box[3], 0.2);
    // The form is at 50 50.
    const last = r.pg.words[r.pg.words.len - 1];
    // "in a form": i n, a space, a, a space, then f o r m.
    try t.expectApproxEqAbs(@as(f64, 50 + 10 * (0.222 + 0.556 + 0.278 + 0.556 + 0.278 + 0.278 + 0.556 + 0.333 + 0.833)), last.box[2], 1e-6);
}

test "a rotated line, ActualText, and colors" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try pageOf(a, "1 0 0 rg BT /F1 10 Tf 0 1 -1 0 100 100 Tm (Up) Tj ET /Span <</ActualText (fi)>> BDC BT /F1 10 Tf 1 0 0 1 10 10 Tm (XY) Tj ET EMC");
    defer r.d.deinit();
    try t.expectEqualStrings("Up\n\nfi", r.text);
    try t.expectEqual(@as(u2, 1), r.pg.chars[0].dir);
    try t.expectEqual(@as(f32, 1), r.pg.chars[0].color[0]);
}

test "damaged content and fonts give text or none, and no crash" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "", "BT (no font) Tj ET", "BT /F9 12 Tf (x) Tj", "BT /F1 1e308 Tf 1e308 0 0 1e308 0 0 Tm (x) Tj ET", "/X1 Do /X1 Do q q q Q Q Q Q Q", "BT /F1 12 Tf [(a) (b) 1 2 /x] TJ ET EMC EMC BDC", "1 0 0 1 0 0 cm 0 0 0 0 0 0 cm BT /F1 12 Tf (zero) Tj ET" }) |body| {
        const r = try pageOf(a, body);
        r.d.deinit();
    }
}
