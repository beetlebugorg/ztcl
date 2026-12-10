//! The inline pass of the Markdown reader: the text of one leaf block
//! becomes events. The scan goes left to right and makes tokens in a
//! list with links both ways, so that a match of emphasis can put its
//! tags beside a run of delimiters in constant time:
//!
//! - Code spans, autolinks, raw HTML, character references, backslash
//!   escapes, and line breaks become their tokens at once.
//! - A run of `*` or `_` (and `~` with GFM) becomes a token and an entry
//!   of the delimiter list, with the flanking rules of the spec.
//! - `[` and `![` go on the bracket stack. At `]`, the reader looks for
//!   an inline link, then a reference link. A match turns the bracket and
//!   the `]` into the tokens of a link, runs the emphasis algorithm on
//!   the delimiters inside, and ends the link brackets before it (no
//!   link in a link). Each bracket has a number, and a link ends each
//!   bracket with a lower number in one step, so the time stays linear.
//! - At the end, the emphasis algorithm of the spec (section 6.2 and
//!   appendix A) runs on the rest: for each closer, the nearest opener of
//!   the same character, with the rule of three, and a lower bound for
//!   each kind of closer, so the time stays linear.
//!
//! Each token has its range in the text of the block, and the events get
//! it in the source through the map of the block (`block.Seg`). A match
//! of emphasis takes the delimiters of an opener from its end and those
//! of a closer from its start. Each text token is a slice of the text of
//! the block, of the table of entities, or of the arena. With GFM,
//! `www.`, `http(s)://`, and `ftp://` start autolinks during the scan,
//! and an email address becomes an autolink in a pass over the text at
//! the end.
//!
//! Each step of the work of the delimiter list and of the brackets spends
//! one compute unit of the meter of the read.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const scan = @import("scan.zig");
const block = @import("block.zig");
const markdown = @import("markdown.zig");
const ucd = @import("../ucd.zig");

const Allocator = std.mem.Allocator;
const Event = markdown.Event;
const nil: i32 = -1;

const TKind = enum { text, softbreak, hardbreak, code, html, delim, link_open, link_close, image_open, image_close, em_open, em_close, strong_open, strong_close, del_open, del_close };

const Tok = struct {
    kind: TKind,
    /// The text; for a run of delimiters, the characters that no match
    /// used.
    text: []const u8 = "",
    url: []const u8 = "",
    title: []const u8 = "",
    /// The range in the text of the block. For a code span and raw HTML,
    /// `tstart` and `tend` are the range of the text inside.
    start: u32 = 0,
    end: u32 = 0,
    tstart: u32 = 0,
    tend: u32 = 0,
    prev: i32 = nil,
    next: i32 = nil,
};

const Delim = struct {
    tok: i32,
    ch: u8,
    orig: usize,
    can_open: bool,
    can_close: bool,
    prev: i32,
    next: i32,
};

const Bracket = struct {
    tok: i32,
    image: bool,
    seq: u32,
    bracket_after: bool = false,
    /// The top of the delimiter list when the bracket opened.
    delim_bottom: i32,
    /// The index of the text after `[` or `![`.
    text_start: usize,
};

pub const Ctx = struct {
    a: Allocator,
    opts: markdown.Options,
    refs: *const std.StringHashMapUnmanaged(block.Def),
    meter: *markdown.Meter,
    /// The map of the block, and the offset of the text in the block.
    segs: []const block.Seg,
    base: usize = 0,
    /// A cell of a table: `\|` is `|` in a code span too.
    cell: bool = false,
};

const Piece = struct { boff: usize, start: u32, end: u32, exact: bool };

const Inline = struct {
    c: Ctx,
    s: []const u8,
    toks: std.ArrayList(Tok) = .empty,
    head: i32 = nil,
    tail: i32 = nil,
    delims: std.ArrayList(Delim) = .empty,
    delim_top: i32 = nil,
    brackets: std.ArrayList(Bracket) = .empty,
    next_seq: u32 = 0,
    /// A link ends each link bracket with a lower number.
    link_floor: u32 = 0,
    /// The last index of a run of backticks of each length, from one scan
    /// of the text, so an opener with no closer costs no second scan.
    backticks: [81]usize = @splat(0),
    scanned_backticks: bool = false,

    fn tok(self: *Inline, i: i32) *Tok {
        return &self.toks.items[@intCast(i)];
    }

    fn push(self: *Inline, t: Tok) !i32 {
        var x = t;
        x.prev = self.tail;
        x.next = nil;
        const idx: i32 = @intCast(self.toks.items.len);
        try self.toks.append(self.c.a, x);
        if (self.tail != nil) self.tok(self.tail).next = idx else self.head = idx;
        self.tail = idx;
        return idx;
    }

    fn insertAfter(self: *Inline, at: i32, t: Tok) !void {
        var x = t;
        const idx: i32 = @intCast(self.toks.items.len);
        const nx = self.tok(at).next;
        x.prev = at;
        x.next = nx;
        try self.toks.append(self.c.a, x);
        self.tok(at).next = idx;
        if (nx != nil) self.tok(nx).prev = idx else self.tail = idx;
    }

    fn insertBefore(self: *Inline, at: i32, t: Tok) !void {
        var x = t;
        const idx: i32 = @intCast(self.toks.items.len);
        const pv = self.tok(at).prev;
        x.prev = pv;
        x.next = at;
        try self.toks.append(self.c.a, x);
        self.tok(at).prev = idx;
        if (pv != nil) self.tok(pv).next = idx else self.head = idx;
    }

    /// A text token of the slice `t` of the text, at its own range.
    fn text(self: *Inline, t: []const u8) !void {
        const st: u32 = @intCast(@intFromPtr(t.ptr) - @intFromPtr(self.s.ptr));
        _ = try self.push(.{ .kind = .text, .text = t, .start = st, .end = st + @as(u32, @intCast(t.len)) });
    }

    /// A text token whose bytes differ from its range.
    fn textAt(self: *Inline, t: []const u8, start: usize, end: usize) !void {
        _ = try self.push(.{ .kind = .text, .text = t, .start = @intCast(start), .end = @intCast(end) });
    }

    // ---- The delimiter list ----

    fn delim(self: *Inline, i: i32) *Delim {
        return &self.delims.items[@intCast(i)];
    }

    fn removeDelim(self: *Inline, i: i32) void {
        const d = self.delim(i);
        if (d.prev != nil) self.delim(d.prev).next = d.next;
        if (d.next != nil) self.delim(d.next).prev = d.prev else self.delim_top = d.prev;
    }

    fn processEmphasis(self: *Inline, bottom: i32) !void {
        // The lower bound of the openers of each kind of closer: the
        // character, whether the closer can open, and its length mod 3.
        var openers_bottom: [3][2][3]i32 = undefined;
        for (&openers_bottom) |*x| for (x) |*y| for (y) |*z| {
            z.* = bottom;
        };
        var closer = if (bottom == nil) self.firstDelim() else self.delim(bottom).next;
        while (closer != nil) {
            try self.c.meter.spend(1);
            const d = self.delim(closer).*;
            if (!d.can_close) {
                closer = d.next;
                continue;
            }
            const ci: usize = switch (d.ch) {
                '*' => 0,
                '_' => 1,
                else => 2,
            };
            const ob = &openers_bottom[ci][@intFromBool(d.can_open)][d.orig % 3];
            var opener = d.prev;
            var found = false;
            while (opener != nil and opener > bottom and opener > ob.*) {
                try self.c.meter.spend(1);
                const o = self.delim(opener).*;
                if (o.ch == d.ch and o.can_open) {
                    if (d.ch == '~') {
                        found = self.tok(o.tok).text.len == self.tok(d.tok).text.len;
                    } else {
                        const odd = (d.can_open or o.can_close) and (o.orig + d.orig) % 3 == 0 and !(o.orig % 3 == 0 and d.orig % 3 == 0);
                        found = !odd;
                    }
                    if (found) break;
                }
                opener = o.prev;
            }
            if (found) {
                const o = self.delim(opener).*;
                const ot = self.tok(o.tok);
                const ct = self.tok(d.tok);
                const use: usize = if (d.ch == '~') ct.text.len else if (ot.text.len >= 2 and ct.text.len >= 2) 2 else 1;
                const u: u32 = @intCast(use);
                // The opener gives the delimiters at its end, the closer
                // those at its start.
                ot.text = ot.text[0 .. ot.text.len - use];
                ot.end -= u;
                const open_start = ot.end;
                const close_end = ct.start + u;
                ct.text = ct.text[use..];
                ct.start += u;
                const kinds: [2]TKind = if (d.ch == '~') .{ .del_open, .del_close } else if (use == 2) .{ .strong_open, .strong_close } else .{ .em_open, .em_close };
                try self.insertAfter(o.tok, .{ .kind = kinds[0], .start = open_start, .end = close_end });
                try self.insertBefore(d.tok, .{ .kind = kinds[1], .start = close_end - u, .end = close_end });
                // The delimiters between the opener and the closer go.
                self.delim(opener).next = closer;
                self.delim(closer).prev = opener;
                if (self.tok(o.tok).text.len == 0) self.removeDelim(opener);
                if (self.tok(d.tok).text.len == 0) {
                    const nx = self.delim(closer).next;
                    self.removeDelim(closer);
                    closer = nx;
                }
            } else {
                ob.* = d.prev;
                const nx = d.next;
                if (!d.can_open) self.removeDelim(closer);
                closer = nx;
            }
        }
        while (self.delim_top != nil and self.delim_top > bottom) self.removeDelim(self.delim_top);
    }

    fn firstDelim(self: *Inline) i32 {
        var i = self.delim_top;
        if (i == nil) return nil;
        while (self.delim(i).prev != nil) i = self.delim(i).prev;
        return i;
    }

    // ---- The scan ----

    fn run(self: *Inline) !void {
        const s = self.s;
        var i: usize = 0;
        while (i < s.len) {
            const c = s[i];
            switch (c) {
                '\n' => i = try self.lineBreak(i, i, false),
                '\\' => {
                    if (i + 1 < s.len and s[i + 1] == '\n') {
                        i = try self.lineBreak(i, i + 1, true);
                    } else if (i + 1 < s.len and scan.isAsciiPunct(s[i + 1])) {
                        try self.textAt(s[i + 1 .. i + 2], i, i + 2);
                        i += 2;
                    } else {
                        try self.text(s[i .. i + 1]);
                        i += 1;
                    }
                },
                '`' => i = try self.codeSpan(i),
                '*', '_' => i = try self.delimRun(i),
                '~' => {
                    if (self.c.opts.gfm.strike) i = try self.delimRun(i) else i = try self.plain(i);
                },
                '[' => {
                    try self.openBracket(i, false);
                    i += 1;
                },
                '!' => {
                    if (i + 1 < s.len and s[i + 1] == '[') {
                        try self.openBracket(i, true);
                        i += 2;
                    } else {
                        try self.text(s[i .. i + 1]);
                        i += 1;
                    }
                },
                ']' => i = try self.closeBracket(i),
                '<' => i = try self.angle(i),
                '&' => {
                    if (scan.charRef(s, i)) |r| {
                        if (r.text.len > 0) {
                            try self.textAt(r.text, i, i + r.len);
                        } else {
                            var out: std.ArrayList(u8) = .empty;
                            try ucd.appendCp(self.c.a, &out, r.cp);
                            try self.textAt(out.items, i, i + r.len);
                        }
                        i += r.len;
                    } else {
                        try self.text(s[i .. i + 1]);
                        i += 1;
                    }
                },
                else => i = try self.plain(i),
            }
        }
        try self.processEmphasis(nil);
    }

    fn isSpecial(self: *const Inline, c: u8) bool {
        return switch (c) {
            '\n', '\\', '`', '*', '_', '[', ']', '!', '<', '&' => true,
            '~' => self.c.opts.gfm.strike,
            else => false,
        };
    }

    /// The first byte at or after `i` that can end a run of plain text or
    /// start an extended autolink: the loop of `plain` makes no change at the
    /// other bytes.
    fn nextStop(self: *const Inline, i: usize) usize {
        const base = comptime bytescan.Set.of("\n\\`*_[]!<&");
        const strike = comptime bytescan.Set.of("~");
        const link = comptime bytescan.Set.of("whf");
        const g = self.c.opts.gfm;
        return switch (@as(u2, @intFromBool(g.strike)) << 1 | @intFromBool(g.autolink)) {
            0 => bytescan.find(base, self.s, i),
            1 => bytescan.find(comptime base.with(link), self.s, i),
            2 => bytescan.find(comptime base.with(strike), self.s, i),
            3 => bytescan.find(comptime base.with(strike).with(link), self.s, i),
        };
    }

    /// A run of plain text, or an extended autolink of GFM.
    fn plain(self: *Inline, start: usize) !usize {
        const s = self.s;
        var i = start;
        while (i < s.len) : (i = self.nextStop(i + 1)) {
            const c = s[i];
            if (i > start and self.isSpecial(c)) break;
            if (self.c.opts.gfm.autolink and (c == 'w' or c == 'h' or c == 'f')) {
                if (extAutolink(s, i)) |al| {
                    if (i > start) try self.text(s[start..i]);
                    const url = if (al.www) try std.mem.concat(self.c.a, u8, &.{ "http://", s[i..al.end] }) else s[i..al.end];
                    _ = try self.push(.{ .kind = .link_open, .url = url, .start = @intCast(i), .end = @intCast(al.end) });
                    try self.text(s[i..al.end]);
                    _ = try self.push(.{ .kind = .link_close });
                    return al.end;
                }
            }
        }
        try self.text(s[start..i]);
        return i;
    }

    /// A line ending at `s[nl]`: a hard break after two spaces or a
    /// backslash (at `from`), a soft break otherwise. The spaces at the
    /// end of the line before it and at the start of the next line go.
    fn lineBreak(self: *Inline, from: usize, nl: usize, backslash: bool) !usize {
        var hard = backslash;
        var start = from;
        if (!backslash and self.tail != nil and self.tok(self.tail).kind == .text) {
            const t = self.tok(self.tail);
            const trimmed = std.mem.trimEnd(u8, t.text, " ");
            const cut = t.text.len - trimmed.len;
            if (cut >= 2) hard = true;
            // Text from a reference or an escape keeps its range.
            if (t.end - t.start == t.text.len) {
                t.end -= @intCast(cut);
                if (hard) start = t.end;
            }
            t.text = trimmed;
        }
        _ = try self.push(.{ .kind = if (hard) .hardbreak else .softbreak, .start = @intCast(start), .end = @intCast(nl + 1) });
        var j = nl + 1;
        while (j < self.s.len and scan.isSpaceOrTab(self.s[j])) j += 1;
        return j;
    }

    fn codeSpan(self: *Inline, i: usize) !usize {
        const s = self.s;
        var j = i;
        while (j < s.len and s[j] == '`') j += 1;
        const n = j - i;
        if (!self.scanned_backticks) {
            self.scanned_backticks = true;
            var k: usize = 0;
            while (k < s.len) {
                if (s[k] != '`') {
                    k += 1;
                    continue;
                }
                const st = k;
                while (k < s.len and s[k] == '`') k += 1;
                if (k - st <= 80) self.backticks[k - st] = st;
            }
        }
        if (n > 80 or self.backticks[n] > i) {
            // Look for a closer of the same length.
            var k = j;
            while (k < s.len) {
                if (s[k] != '`') {
                    k += 1;
                    continue;
                }
                try self.c.meter.spend(1);
                const st = k;
                while (k < s.len and s[k] == '`') k += 1;
                if (k - st == n) {
                    _ = try self.push(.{ .kind = .code, .text = try self.codeText(s[j..st]), .start = @intCast(i), .end = @intCast(k), .tstart = @intCast(j), .tend = @intCast(st) });
                    return k;
                }
            }
        }
        try self.text(s[i..j]);
        return j;
    }

    fn codeText(self: *Inline, raw: []const u8) ![]const u8 {
        var t = raw;
        if (std.mem.indexOfScalar(u8, t, '\n') != null or (self.c.cell and std.mem.indexOf(u8, t, "\\|") != null)) {
            var out: std.ArrayList(u8) = .empty;
            var k: usize = 0;
            while (k < t.len) : (k += 1) {
                const ch = t[k];
                if (self.c.cell and ch == '\\' and k + 1 < t.len and t[k + 1] == '|') continue;
                try out.append(self.c.a, if (ch == '\n') ' ' else ch);
            }
            t = out.items;
        }
        if (t.len >= 2 and t[0] == ' ' and t[t.len - 1] == ' ') {
            for (t) |ch| {
                if (ch != ' ') return t[1 .. t.len - 1];
            }
        }
        return t;
    }

    fn delimRun(self: *Inline, i: usize) !usize {
        const s = self.s;
        const c = s[i];
        var j = i;
        while (j < s.len and s[j] == c) j += 1;
        const n = j - i;
        const before = scan.cpBefore(s, i);
        const after = scan.cpAt(s, j);
        const bs = scan.isUnicodeSpace(before);
        const bp = scan.isUnicodePunct(before);
        const as = scan.isUnicodeSpace(after);
        const ap = scan.isUnicodePunct(after);
        const left = !as and (!ap or bs or bp);
        const right = !bs and (!bp or as or ap);
        var can_open = left;
        var can_close = right;
        if (c == '_') {
            can_open = left and (!right or bp);
            can_close = right and (!left or ap);
        } else if (c == '~' and n > 2) {
            can_open = false;
            can_close = false;
        }
        const t = try self.push(.{ .kind = .delim, .text = s[i..j], .start = @intCast(i), .end = @intCast(j) });
        if (can_open or can_close) {
            const idx: i32 = @intCast(self.delims.items.len);
            try self.delims.append(self.c.a, .{ .tok = t, .ch = c, .orig = n, .can_open = can_open, .can_close = can_close, .prev = self.delim_top, .next = nil });
            if (self.delim_top != nil) self.delim(self.delim_top).next = idx;
            self.delim_top = idx;
        }
        return j;
    }

    // ---- Links ----

    fn openBracket(self: *Inline, i: usize, image: bool) !void {
        const len: usize = if (image) 2 else 1;
        const t = try self.push(.{ .kind = .text, .text = self.s[i .. i + len], .start = @intCast(i), .end = @intCast(i + len) });
        if (self.brackets.items.len > 0) self.brackets.items[self.brackets.items.len - 1].bracket_after = true;
        try self.brackets.append(self.c.a, .{ .tok = t, .image = image, .seq = self.next_seq, .delim_bottom = self.delim_top, .text_start = i + len });
        self.next_seq += 1;
    }

    fn closeBracket(self: *Inline, i: usize) !usize {
        const s = self.s;
        try self.c.meter.spend(1);
        if (self.brackets.items.len == 0) {
            try self.text(s[i .. i + 1]);
            return i + 1;
        }
        const opener = self.brackets.items[self.brackets.items.len - 1];
        if (!opener.image and opener.seq < self.link_floor) {
            _ = self.brackets.pop();
            try self.text(s[i .. i + 1]);
            return i + 1;
        }
        var url: []const u8 = "";
        var title: []const u8 = "";
        var end: ?usize = null;
        // An inline link: ( destination title ).
        if (i + 1 < s.len and s[i + 1] == '(') {
            var j = scan.spnl(s, i + 2);
            var dest_text: []const u8 = "";
            var ok = true;
            if (j < s.len and s[j] != ')') {
                if (scan.linkDest(s, j)) |d| {
                    dest_text = d.text;
                    j = d.end;
                } else ok = false;
            }
            if (ok) {
                var title_text: []const u8 = "";
                const k = scan.spnl(s, j);
                if (k > j) {
                    if (scan.linkTitle(s, k)) |t| {
                        title_text = t.text;
                        j = scan.spnl(s, t.end);
                    } else j = k;
                }
                if (j < s.len and s[j] == ')') {
                    url = try scan.unescape(self.c.a, dest_text);
                    title = try scan.unescape(self.c.a, title_text);
                    end = j + 1;
                }
            }
        }
        // A reference link: full, collapsed, or shortcut.
        if (end == null) {
            var key: ?[]const u8 = null;
            var after = i + 1;
            if (scan.linkLabel(s, i + 1)) |l| {
                key = l.text;
                after = l.end;
            } else if (!opener.bracket_after) {
                key = s[opener.text_start..i];
                if (std.mem.startsWith(u8, s[i + 1 ..], "[]")) after = i + 3;
            }
            if (key) |k| {
                if (k.len <= 999) {
                    const norm = try scan.normalizeLabel(self.c.a, k);
                    if (self.c.refs.get(norm)) |def| {
                        url = def.url;
                        title = def.title;
                        end = after;
                    }
                }
            }
        }
        const e = end orelse {
            _ = self.brackets.pop();
            try self.text(s[i .. i + 1]);
            return i + 1;
        };
        const ot = self.tok(opener.tok);
        ot.kind = if (opener.image) .image_open else .link_open;
        ot.url = url;
        ot.title = title;
        ot.text = "";
        ot.end = @intCast(e);
        _ = try self.push(.{ .kind = if (opener.image) .image_close else .link_close });
        try self.processEmphasis(opener.delim_bottom);
        _ = self.brackets.pop();
        if (!opener.image) self.link_floor = self.next_seq;
        return e;
    }

    fn angle(self: *Inline, i: usize) !usize {
        const s = self.s;
        if (scan.autolinkUri(s, i)) |n| {
            const raw = s[i + 1 .. i + n - 1];
            _ = try self.push(.{ .kind = .link_open, .url = raw, .start = @intCast(i), .end = @intCast(i + n) });
            try self.text(raw);
            _ = try self.push(.{ .kind = .link_close });
            return i + n;
        }
        if (scan.autolinkEmail(s, i)) |n| {
            const raw = s[i + 1 .. i + n - 1];
            _ = try self.push(.{ .kind = .link_open, .url = try std.mem.concat(self.c.a, u8, &.{ "mailto:", raw }), .start = @intCast(i), .end = @intCast(i + n) });
            try self.text(raw);
            _ = try self.push(.{ .kind = .link_close });
            return i + n;
        }
        if (scan.rawHtml(s, i)) |n| {
            _ = try self.push(.{ .kind = .html, .text = s[i .. i + n], .start = @intCast(i), .end = @intCast(i + n), .tstart = @intCast(i), .tend = @intCast(i + n) });
            return i + n;
        }
        try self.text(s[i .. i + 1]);
        return i + 1;
    }

    // ---- Output ----

    fn pos(self: *const Inline, i: usize) u32 {
        return block.srcPos(self.c.segs, self.c.base + i);
    }

    fn ev(self: *Inline, out: *std.ArrayList(Event), e: Event) !void {
        try out.append(self.c.a, e);
    }

    fn emit(self: *Inline, out: *std.ArrayList(Event)) !void {
        const a = self.c.a;
        // Join the neighbor text tokens and the runs that no match used,
        // for the autolinks of email addresses, and keep the range of
        // each piece.
        var depth: usize = 0;
        var links: usize = 0;
        var i = self.head;
        var buf: std.ArrayList(u8) = .empty;
        var pieces: std.ArrayList(Piece) = .empty;
        while (i != nil) {
            const t = self.tok(i).*;
            i = t.next;
            if (t.kind == .text or t.kind == .delim) {
                if (t.text.len > 0) {
                    const exact = t.end - t.start == t.text.len and @intFromPtr(t.text.ptr) == @intFromPtr(self.s.ptr) + t.start;
                    try pieces.append(a, .{ .boff = buf.items.len, .start = t.start, .end = t.end, .exact = exact });
                    try buf.appendSlice(a, t.text);
                }
                const nk = if (i != nil) self.tok(i).kind else TKind.code;
                if (nk == .text or nk == .delim) continue;
                if (pieces.items.len == 0) continue;
                try self.flushText(out, try a.dupe(u8, buf.items), pieces.items, links == 0);
                buf.clearRetainingCapacity();
                pieces.clearRetainingCapacity();
                continue;
            }
            const st = self.pos(t.start);
            const en = self.pos(t.end);
            switch (t.kind) {
                .softbreak => try self.ev(out, .{ .kind = .softbreak, .start = st, .end = en }),
                .hardbreak => try self.ev(out, .{ .kind = .hardbreak, .start = st, .end = en }),
                .code, .html => {
                    if (depth + 1 > self.c.opts.max_nesting) return error.MarkdownNesting;
                    const k: markdown.Kind = if (t.kind == .code) .code else .html;
                    try self.ev(out, .{ .kind = k, .start = st, .end = en });
                    try self.ev(out, .{ .kind = .text, .text = t.text, .start = self.pos(t.tstart), .end = self.pos(t.tend) });
                    try self.ev(out, .{ .kind = k, .exit = true });
                },
                .link_open, .image_open, .em_open, .strong_open, .del_open => {
                    depth += 1;
                    if (depth > self.c.opts.max_nesting) return error.MarkdownNesting;
                    const k: markdown.Kind = switch (t.kind) {
                        .link_open => .link,
                        .image_open => .image,
                        .em_open => .emphasis,
                        .strong_open => .strong,
                        else => .strike,
                    };
                    if (k == .link or k == .image) links += 1;
                    try self.ev(out, .{ .kind = k, .start = st, .end = en, .url = t.url, .title = t.title });
                },
                .link_close, .image_close, .em_close, .strong_close, .del_close => {
                    depth -= 1;
                    const k: markdown.Kind = switch (t.kind) {
                        .link_close => .link,
                        .image_close => .image,
                        .em_close => .emphasis,
                        .strong_close => .strong,
                        else => .strike,
                    };
                    if (k == .link or k == .image) links -= 1;
                    try self.ev(out, .{ .kind = k, .exit = true });
                },
                .text, .delim => unreachable,
            }
        }
    }

    /// The source offset of the offset `off` of a joined text.
    fn bufPos(self: *const Inline, pieces: []const Piece, off: usize) u32 {
        var k: usize = pieces.len;
        while (k > 0) {
            k -= 1;
            const p = pieces[k];
            if (p.boff <= off) {
                if (p.exact) return self.pos(p.start + (off - p.boff));
                return self.pos(if (off == p.boff) p.start else p.end);
            }
        }
        return self.pos(0);
    }

    /// One text event, or with GFM the text and the links of the email
    /// addresses in it.
    fn flushText(self: *Inline, out: *std.ArrayList(Event), t: []const u8, pieces: []const Piece, may_link: bool) !void {
        if (t.len == 0) return;
        const st = self.pos(pieces[0].start);
        const en = self.pos(pieces[pieces.len - 1].end);
        if (!(self.c.opts.gfm.autolink and may_link) or std.mem.indexOfScalar(u8, t, '@') == null) {
            try self.ev(out, .{ .kind = .text, .text = t, .start = st, .end = en });
            return;
        }
        var start: usize = 0;
        var k: usize = 0;
        while (std.mem.indexOfScalarPos(u8, t, k, '@')) |at| {
            k = at + 1;
            const em = emailAround(t, at) orelse continue;
            if (em.start < start) continue;
            const a0 = self.bufPos(pieces, em.start);
            const a1 = self.bufPos(pieces, em.end);
            if (em.start > start) try self.ev(out, .{ .kind = .text, .text = t[start..em.start], .start = self.bufPos(pieces, start), .end = a0 });
            const addr = t[em.start..em.end];
            try self.ev(out, .{ .kind = .link, .url = try std.mem.concat(self.c.a, u8, &.{ "mailto:", addr }), .start = a0, .end = a1 });
            try self.ev(out, .{ .kind = .text, .text = addr, .start = a0, .end = a1 });
            try self.ev(out, .{ .kind = .link, .exit = true });
            start = em.end;
            k = em.end;
        }
        if (start < t.len) try self.ev(out, .{ .kind = .text, .text = t[start..], .start = self.bufPos(pieces, start), .end = en });
    }
};

/// The events of the inline text `s` of one block.
pub fn parse(c: Ctx, s: []const u8, out: *std.ArrayList(Event)) !void {
    try c.meter.spendBytes(s.len);
    var self: Inline = .{ .c = c, .s = s };
    try self.run();
    try self.emit(out);
}

// ---- The extended autolinks of GFM ----

const ExtLink = struct { end: usize, www: bool };

fn extAutolink(s: []const u8, i: usize) ?ExtLink {
    if (i > 0) {
        switch (s[i - 1]) {
            ' ', '\t', '\n', '*', '_', '~', '(' => {},
            else => return null,
        }
    }
    var www = false;
    var d: usize = undefined;
    if (std.mem.startsWith(u8, s[i..], "www.")) {
        www = true;
        d = i;
    } else if (std.mem.startsWith(u8, s[i..], "http://")) {
        d = i + 7;
    } else if (std.mem.startsWith(u8, s[i..], "https://")) {
        d = i + 8;
    } else if (std.mem.startsWith(u8, s[i..], "ftp://")) {
        d = i + 6;
    } else return null;
    const dend = validDomain(s, d) orelse return null;
    var end = dend;
    while (end < s.len and !scan.isSpaceOrEnd(s, end) and s[end] != '<') end += 1;
    end = trimTrail(s, i, end);
    if (end <= d) return null;
    return .{ .end = end, .www = www };
}

/// A domain at `s[i]`: segments of alphanumerics, `_`, and `-` with dots
/// between, at least one dot, and no `_` in the last two segments.
fn validDomain(s: []const u8, i: usize) ?usize {
    var j = i;
    var dots: usize = 0;
    var underscore_last = false;
    var underscore_prev = false;
    var seg_len: usize = 0;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (c == '.') {
            if (seg_len == 0) break;
            dots += 1;
            underscore_prev = underscore_last;
            underscore_last = false;
            seg_len = 0;
        } else if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c >= 0x80) {
            if (c == '_') underscore_last = true;
            seg_len += 1;
        } else break;
    }
    if (seg_len == 0 and j > i and s[j - 1] == '.') {
        j -= 1;
        dots -= 1;
        underscore_last = underscore_prev;
    }
    if (dots == 0 or underscore_last or underscore_prev) return null;
    return j;
}

/// The end of a link without its trailing punctuation, an unbalanced
/// `)`, or a character reference at its end.
fn trimTrail(s: []const u8, start: usize, end0: usize) usize {
    var end = end0;
    while (end > start) {
        const c = s[end - 1];
        switch (c) {
            '?', '!', '.', ',', ':', '*', '_', '~', '\'', '"' => end -= 1,
            ')' => {
                var open: usize = 0;
                var close: usize = 0;
                for (s[start..end]) |x| {
                    if (x == '(') open += 1;
                    if (x == ')') close += 1;
                }
                if (close > open) end -= 1 else break;
            },
            ';' => {
                var k = end - 1;
                while (k > start and std.ascii.isAlphanumeric(s[k - 1])) k -= 1;
                if (k > start and s[k - 1] == '&' and k < end - 1) {
                    end = k - 1;
                } else break;
            },
            else => break,
        }
    }
    return end;
}

/// The email address around the `@` at `t[at]`.
fn emailAround(t: []const u8, at: usize) ?struct { start: usize, end: usize } {
    var st = at;
    while (st > 0) {
        const c = t[st - 1];
        if (std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '_' or c == '+') st -= 1 else break;
    }
    if (st == at) return null;
    var j = at + 1;
    var dots: usize = 0;
    while (j < t.len) : (j += 1) {
        const c = t[j];
        if (c == '.') {
            if (j + 1 >= t.len or !(std.ascii.isAlphanumeric(t[j + 1]) or t[j + 1] == '-' or t[j + 1] == '_')) break;
            dots += 1;
        } else if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_')) break;
    }
    if (dots == 0 or j == at + 1) return null;
    const last = t[j - 1];
    if (last == '-' or last == '_') return null;
    return .{ .start = st, .end = j };
}
