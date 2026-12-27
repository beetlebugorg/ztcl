//! The decoder of the bytes of a terminal to events: keys, pastes, mouse
//! reports, focus changes, and size reports. The line editor of the
//! shell, `ztcl top`, and the module `ztcl::keys` use it.
//!
//! `Decoder.feed` keeps the bytes. `event` gives one event at a time, or
//! null while a sequence is not complete, and `next` gives only the keys
//! and the pastes, for the line editor:
//!
//! - A printable byte or a UTF-8 sequence is a character. A byte that is
//!   not valid UTF-8 is U+FFFD.
//! - A byte below 0x20 is a control key. Enter is CR or LF, Tab is 0x09,
//!   and Backspace is 0x7F or 0x08.
//! - `ESC [` starts a CSI sequence: parameters, then a final byte. The
//!   arrows, Home, End, Insert, Delete, Page Up, Page Down, the function
//!   keys, and Shift-Tab come this way, with the modifier parameter of
//!   xterm (`1;5C` is Ctrl-Right). `ESC O` is the same in the
//!   application cursor mode, and the keys of the keypad.
//! - `ESC [ CODE ; MODS u` (CSI u, and the protocol of Kitty) and
//!   `ESC [ 27 ; MODS ; CODE ~` (modifyOtherKeys of xterm) give the same
//!   key as the older form of that key. The release of a key gives no
//!   event.
//! - `ESC [ <` is a mouse report in the SGR form, `ESC [ M` and 3 bytes
//!   the first form of xterm, and `ESC [ B ; X ; Y M` the form of urxvt.
//! - `ESC [ I` and `ESC [ O` are the focus, and `ESC [ 48 ; ROWS ; COLS
//!   ... t` is the size of the window (mode 2048).
//! - `ESC [200~` starts a bracketed paste, and `ESC [201~` ends it. The
//!   bytes between them are one `paste` key, with no decoding.
//! - `ESC` and another key is that key with Alt.
//! - A lone `ESC` is ambiguous until the next byte comes. The caller
//!   waits a short time, then calls `next` with `flush` true, and the
//!   decoder gives the Escape key. A paste and a UTF-8 sequence are not
//!   ambiguous, so they wait for their end also with `flush`.
//! - A sequence that is broken or that the decoder does not know gives
//!   no event. A byte that cannot be in a sequence ends it, and the
//!   decoder reads that byte as the start of the next event.
//!
//! The decoder reads each byte of a paste one time, and it moves the
//! waiting bytes only at a `feed`, so the work is linear in the input.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Special = enum {
    enter,
    tab,
    shift_tab,
    backspace,
    escape,
    up,
    down,
    left,
    right,
    home,
    end,
    insert,
    delete,
    page_up,
    page_down,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    f13,
    f14,
    f15,
    f16,
    f17,
    f18,
    f19,
    f20,

    /// The function key F`n`, from 1 to 20.
    pub fn function(n: usize) Special {
        return @fromBackingInt(@backingInt(Special.f1) + @as(@typeInfo(Special).@"enum".tag_type, @intCast(n - 1)));
    }
};

pub const Code = union(enum) {
    /// A printable code point.
    char: u21,
    /// A control key: the lower-case letter, or one of `@ [ \ ] ^ _`.
    ctrl: u8,
    special: Special,
    /// The bytes of a bracketed paste.
    paste: []const u8,
};

pub const Key = struct {
    code: Code,
    alt: bool = false,
    ctrl: bool = false,
    shift: bool = false,
    meta: bool = false,

    pub fn ch(c: u21) Key {
        return .{ .code = .{ .char = c } };
    }

    pub fn ctl(c: u8) Key {
        return .{ .code = .{ .ctrl = c } };
    }

    pub fn sp(s: Special) Key {
        return .{ .code = .{ .special = s } };
    }

    pub fn eql(a: Key, b: Key) bool {
        if (a.alt != b.alt or a.ctrl != b.ctrl or a.shift != b.shift or a.meta != b.meta) return false;
        return switch (a.code) {
            .char => |c| b.code == .char and b.code.char == c,
            .ctrl => |c| b.code == .ctrl and b.code.ctrl == c,
            .special => |s| b.code == .special and b.code.special == s,
            .paste => false,
        };
    }
};

pub const Mouse = struct {
    pub const Action = enum { press, release, move, wheel };

    action: Action,
    /// 1 to 3 for the left, middle, and right button, 4 to 7 for the
    /// wheel up, down, left, and right, 8 to 11 for the other buttons, and
    /// 0 for a move with no button or a release with no number.
    button: u8,
    /// The cell, as the terminal sends it: 1, 1 is the top left cell.
    x: u32,
    y: u32,
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
};

pub const Event = union(enum) {
    key: Key,
    mouse: Mouse,
    /// True when the terminal gets the focus.
    focus: bool,
    resize: struct { cols: u32, rows: u32 },
};

const paste_start = "\x1b[200~";
const paste_end = "\x1b[201~";

/// The most bytes of a CSI sequence. A longer one is broken.
const max_csi = 256;

pub const Decoder = struct {
    a: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    /// The bytes of `buf` before `pos` are decoded.
    pos: usize = 0,
    /// The bytes of an open paste before `scan` have no end mark.
    scan: usize = 0,

    pub fn init(a: std.mem.Allocator) Decoder {
        return .{ .a = a };
    }

    pub fn deinit(d: *Decoder) void {
        d.buf.deinit(d.a);
    }

    /// Adds bytes. The bytes of a `paste` key from before are then not
    /// valid.
    pub fn feed(d: *Decoder, bytes: []const u8) std.mem.Allocator.Error!void {
        if (d.pos > 0) {
            const rest = d.buf.items[d.pos..];
            std.mem.copyForwards(u8, d.buf.items, rest);
            d.buf.items.len = rest.len;
            d.scan -|= d.pos;
            d.pos = 0;
            // The memory of a large paste goes back.
            if (rest.len == 0 and d.buf.capacity > 1 << 16) d.buf.clearAndFree(d.a);
        }
        try d.buf.appendSlice(d.a, bytes);
    }

    /// True when bytes wait for decoding.
    pub fn pending(d: *const Decoder) bool {
        return d.pos < d.buf.items.len;
    }

    /// The next key or paste, or null when the bytes are not a complete
    /// key yet. The other events go away, and so does a character with
    /// Ctrl that has no control code, such as Ctrl-1.
    pub fn next(d: *Decoder, flush: bool) ?Key {
        while (d.event(flush)) |e| switch (e) {
            .key => |k| if (k.code != .char or !(k.ctrl or k.meta)) return k,
            else => {},
        };
        return null;
    }

    /// The next event, or null when the bytes are not a complete event
    /// yet. With `flush`, an escape sequence that is not complete gives
    /// what it has: a lone ESC is the Escape key. The bytes of a paste are
    /// valid until the next `feed`.
    pub fn event(d: *Decoder, flush: bool) ?Event {
        while (d.pending()) {
            const b = d.buf.items[d.pos..];
            if (std.mem.startsWith(u8, b, paste_start)) {
                const from = @max(d.scan, d.pos + paste_start.len);
                const end = std.mem.findPos(u8, d.buf.items, from, paste_end) orelse {
                    // The last bytes can be the start of the end mark.
                    d.scan = @max(from, d.buf.items.len -| (paste_end.len - 1));
                    return null;
                };
                const text = d.buf.items[d.pos + paste_start.len .. end];
                d.pos = end + paste_end.len;
                return .{ .key = .{ .code = .{ .paste = text } } };
            }
            const s = step(b, flush);
            d.pos += s.len;
            if (s.event) |e| return e;
            if (s.len == 0) return null;
        }
        return null;
    }

    /// The bytes that one step reads, and their event. No bytes: the
    /// sequence is not complete. Bytes with no event: an unknown or a
    /// broken sequence.
    const Step = struct {
        event: ?Event = null,
        len: usize = 0,

        const wait: Step = .{};

        fn skip(n: usize) Step {
            return .{ .len = n };
        }

        fn key(k: Key, n: usize) Step {
            return .{ .event = .{ .key = k }, .len = n };
        }
    };

    fn step(b: []const u8, flush: bool) Step {
        if (b[0] != 0x1B) return single(b);
        if (b.len == 1) return if (flush) .key(Key.sp(.escape), 1) else .wait;
        switch (b[1]) {
            '[' => return csi(b, flush),
            'O' => return ss3(b, flush),
            0x1B => return .key(Key.sp(.escape), 1),
            else => {},
        }
        // Alt and a key.
        var s = single(b[1..]);
        if (s.len == 0) return .wait;
        s.len += 1;
        s.event.?.key.alt = true;
        return s;
    }

    /// The key of a byte or of a UTF-8 sequence.
    fn single(b: []const u8) Step {
        const c = b[0];
        switch (c) {
            '\r', '\n' => return .key(Key.sp(.enter), 1),
            '\t' => return .key(Key.sp(.tab), 1),
            0x7F, 0x08 => return .key(Key.sp(.backspace), 1),
            0x00 => return .key(Key.ctl('@'), 1),
            0x01...0x07, 0x0B, 0x0C, 0x0E...0x1A => return .key(Key.ctl(c - 1 + 'a'), 1),
            0x1C...0x1F => return .key(Key.ctl(c - 0x1C + '\\'), 1),
            0x1B => return .key(Key.sp(.escape), 1),
            else => {},
        }
        const n = utf8Len(b);
        if (n == 0) return .wait;
        // A byte alone is ASCII, or it is not valid.
        if (n == 1 and c >= 0x80) return .key(Key.ch(0xFFFD), 1);
        return .key(Key.ch(std.unicode.utf8Decode(b[0..n]) catch 0xFFFD), n);
    }

    /// `ESC O` and a final byte: the arrows and the keypad in their
    /// application modes. With another byte after it, `ESC O` is Alt-O.
    fn ss3(b: []const u8, flush: bool) Step {
        const alt_o: Step = .key(.{ .code = .{ .char = 'O' }, .alt = true }, 2);
        var j: usize = 2;
        while (j < b.len and (std.ascii.isDigit(b[j]) or b[j] == ';')) j += 1;
        if (j > max_csi) return .skip(j);
        if (j == b.len) return if (!flush) .wait else if (j == 2) alt_o else .skip(j);
        const c = b[j];
        const k: Key = switch (c) {
            'M' => Key.sp(.enter),
            'I' => Key.sp(.tab),
            'X' => Key.ch('='),
            'j'...'y' => Key.ch(c - 'j' + '*'),
            else => if (letterKey(c)) |s| Key.sp(s) else return if (j == 2) alt_o else .skip(j),
        };
        return .key(k, j + 1);
    }

    /// A CSI sequence: `ESC [`, the parameters, and a final byte.
    fn csi(b: []const u8, flush: bool) Step {
        const alt_bracket: Step = .key(.{ .code = .{ .char = '[' }, .alt = true }, 2);
        var j: usize = 2;
        while (j < b.len and b[j] >= 0x20 and b[j] < 0x40) j += 1;
        if (j > max_csi) return .skip(j);
        if (j == b.len) return if (!flush) .wait else if (j == 2) alt_bracket else .skip(j);
        const final = b[j];
        const len = j + 1;
        // A byte that cannot be in a sequence ends it, with no key.
        if (final < 0x40 or final > 0x7E) return if (j == 2) alt_bracket else .skip(j);
        const params = b[2..j];
        if (params.len == 0) switch (final) {
            // The console of Linux: `ESC [ [ A` to `E` are F1 to F5.
            '[' => {
                if (b.len == len) return if (flush) .skip(len) else .wait;
                const c = b[len];
                return if (c >= 'A' and c <= 'E') .key(Key.sp(.function(c - 'A' + 1)), len + 1) else .skip(len);
            },
            'M' => {
                if (b.len < len + 3) return if (flush) .skip(b.len) else .wait;
                return mouse(b[len] -| 32, b[len + 1] -| 32, b[len + 2] -| 32, .first, len + 3);
            },
            'I', 'O' => return .{ .event = .{ .focus = final == 'I' }, .len = len },
            else => {},
        };
        if (params.len > 0 and params[0] == '<') {
            const p = Params.parse(params[1..]) orelse return .skip(len);
            if (final != 'M' and final != 'm') return .skip(len);
            return mouse(p.get(0, 0), p.get(1, 0), p.get(2, 0), if (final == 'm') .sgr_release else .sgr, len);
        }
        const p = Params.parse(params) orelse return .skip(len);
        switch (final) {
            'M' => return mouse(p.get(0, 0) -| 32, p.get(1, 0), p.get(2, 0), .first, len),
            't' => {
                const rows, const cols = .{ p.get(1, 0), p.get(2, 0) };
                if (p.get(0, 0) != 48 or rows == 0 or cols == 0) return .skip(len);
                return .{ .event = .{ .resize = .{ .cols = cols, .rows = rows } }, .len = len };
            },
            else => {},
        }
        // The kind of the event, after the modifiers: 3 is a release.
        if (p.sub(1, 1, 1) == 3) return .skip(len);
        // The modifiers: 1 + (shift 1, alt 2, ctrl 4, super 8, hyper 16,
        // meta 32). xterm has Meta in the place of super.
        const m = p.get(1, 1) -| 1;
        const mods: Key = .{ .code = undefined, .shift = m & 1 != 0, .alt = m & 2 != 0, .ctrl = m & 4 != 0, .meta = m & (8 | 32) != 0 };
        const k: Key = switch (final) {
            'u' => codeKey(p.get(0, 0), p.sub(0, 1, 0), p.get(2, 0), mods) orelse return .skip(len),
            '~' => if (p.get(0, 0) == 27) codeKey(p.get(2, 0), 0, 0, mods) orelse return .skip(len) else withMods(tildeKey(p.get(0, 0)) orelse return .skip(len), mods),
            else => blk: {
                if (p.get(0, 1) != 1) return .skip(len);
                break :blk withMods(letterKey(final) orelse return .skip(len), mods);
            },
        };
        return .key(k, len);
    }

    fn withMods(s: Special, mods: Key) Key {
        var k = mods;
        k.code = .{ .special = s };
        // Shift is part of the name of `shift_tab`.
        if (s == .shift_tab) k.shift = false;
        return k;
    }

    fn letterKey(c: u8) ?Special {
        return switch (c) {
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            'H' => .home,
            'F' => .end,
            'Z' => .shift_tab,
            'P'...'S' => .function(c - 'P' + 1),
            else => null,
        };
    }

    fn tildeKey(n: u32) ?Special {
        return switch (n) {
            1, 7 => .home,
            2 => .insert,
            3 => .delete,
            4, 8 => .end,
            5 => .page_up,
            6 => .page_down,
            11...15 => .function(n - 10),
            17...21 => .function(n - 11),
            23...26 => .function(n - 12),
            28, 29 => .function(n - 13),
            31...34 => .function(n - 14),
            else => null,
        };
    }

    /// The key of a code point with modifiers: the same key as its older
    /// form. `shifted` is the code point with Shift, and `text` the text of
    /// the key, or 0.
    fn codeKey(cp: u32, shifted: u32, text: u32, mods: Key) ?Key {
        const s: ?Special = switch (cp) {
            '\r', 57414 => .enter,
            '\t' => if (mods.shift) .shift_tab else .tab,
            0x08, 0x7F => .backspace,
            0x1B => .escape,
            57376...57383 => .function(cp - 57376 + 13),
            57417 => .left,
            57418 => .right,
            57419 => .up,
            57420 => .down,
            57421 => .page_up,
            57422 => .page_down,
            57423 => .home,
            57424 => .end,
            57425 => .insert,
            57426 => .delete,
            else => null,
        };
        if (s) |x| return withMods(x, mods);
        var k = mods;
        const base: u32 = switch (cp) {
            // The digits and the signs of the keypad.
            57399...57416 => "0123456789./*-+\r=,"[cp - 57399],
            0 => text,
            else => cp,
        };
        if (k.ctrl and base < 0x80) {
            const c: u8 = @intCast(base);
            const code: ?u8 = switch (c) {
                'a'...'z', '@', '['...'_' => c,
                'A'...'Z' => std.ascii.toLower(c),
                ' ' => '@',
                else => null,
            };
            if (code) |x| {
                k.code = .{ .ctrl = x };
                k.ctrl = false;
                if (std.ascii.isUpper(c)) k.shift = true;
                return k;
            }
        }
        var c = base;
        if (text != 0) {
            c = text;
        } else if (k.shift and shifted != 0) {
            c = shifted;
        } else if (k.shift and c < 0x80) c = std.ascii.toUpper(@intCast(c));
        // The older form has no Shift for a character that Shift makes.
        // The key keeps it for a character that has no shifted form here.
        k.shift = k.shift and c == base and (c >= 0x80 or c == ' ' or std.ascii.isDigit(@intCast(c)));
        if (c < 0x20 or c > 0x10FFFF or (c >= 0xD800 and c < 0xE000) or (c >= 57344 and c <= 63743)) return null;
        k.code = .{ .char = @intCast(c) };
        return k;
    }

    const MouseForm = enum { first, sgr, sgr_release };

    /// A mouse report with the button code `c`: the button in bits 0, 1,
    /// 6, and 7, Shift 4, Alt 8, Ctrl 16, and a move 32.
    fn mouse(c: u32, x: u32, y: u32, form: MouseForm, len: usize) Step {
        if (x == 0 or y == 0 or c > 255) return .skip(len);
        const low: u8 = @intCast(c & 3);
        const wheel = c & 192 == 64;
        const button: u8 = switch (c & 192) {
            0 => if (low == 3) 0 else low + 1,
            64 => low + 4,
            else => low + 8,
        };
        return .{ .len = len, .event = .{ .mouse = .{
            .action = if (c & 32 != 0) .move else if (wheel) .wheel else if (form == .sgr_release or (form == .first and button == 0)) .release else .press,
            .button = button,
            .x = x,
            .y = y,
            .shift = c & 4 != 0,
            .alt = c & 8 != 0,
            .ctrl = c & 16 != 0,
        } } };
    }
};

/// The numbers of a CSI sequence: up to 6 parameters with `;` between
/// them, each with up to 3 parts with `:` between them.
const Params = struct {
    n: [6][3]?u32 = @splat(@splat(null)),

    /// Null when a byte is not a digit, `;`, or `:`: a private sequence,
    /// or one with an intermediate byte.
    fn parse(s: []const u8) ?Params {
        var p: Params = .{};
        var i: usize = 0;
        var k: usize = 0;
        for (s) |c| switch (c) {
            '0'...'9' => if (i < p.n.len and k < p.n[0].len) {
                p.n[i][k] = (p.n[i][k] orelse 0) *| 10 +| (c - '0');
            },
            ';' => {
                i += 1;
                k = 0;
            },
            ':' => k += 1,
            else => return null,
        };
        return p;
    }

    fn get(p: *const Params, i: usize, default: u32) u32 {
        return p.sub(i, 0, default);
    }

    fn sub(p: *const Params, i: usize, k: usize, default: u32) u32 {
        return p.n[i][k] orelse default;
    }
};

/// The length of the UTF-8 sequence at the start of `b`: 1 for a byte
/// that starts no valid sequence, and 0 when the bytes are valid so far
/// and more must come.
pub fn utf8Len(b: []const u8) usize {
    const n = std.unicode.utf8ByteSequenceLength(b[0]) catch return 1;
    for (b[1..@min(n, b.len)], 1..) |c, i| {
        const ok = switch (if (i == 1) b[0] else 0) {
            0xE0 => c >= 0xA0 and c < 0xC0,
            0xED => c >= 0x80 and c < 0xA0,
            0xF0 => c >= 0x90 and c < 0xC0,
            0xF4 => c >= 0x80 and c < 0x90,
            else => c & 0xC0 == 0x80,
        };
        if (!ok) return 1;
    }
    if (b.len < n) return 0;
    return if (std.unicode.utf8ValidateSlice(b[0..n])) n else 1;
}

test "the decoder" {
    const t = std.testing;
    var d = Decoder.init(t.allocator);
    defer d.deinit();
    try d.feed("\x1bOP\x1b[11~");
    try t.expect(d.next(false).?.eql(Key.sp(.f1)));
    try t.expect(d.next(false).?.eql(Key.sp(.f1)));
    try d.feed("a\x01\x1b[A\x1b[1;5C\x1bb\xc3\xa9\x7f\x1b[3~\r");
    try t.expect(d.next(false).?.eql(Key.ch('a')));
    try t.expect(d.next(false).?.eql(Key.ctl('a')));
    try t.expect(d.next(false).?.eql(Key.sp(.up)));
    const cr = d.next(false).?;
    try t.expect(cr.ctrl and cr.code.special == .right);
    const ab = d.next(false).?;
    try t.expect(ab.alt and ab.code.char == 'b');
    try t.expect(d.next(false).?.eql(Key.ch(0xE9)));
    try t.expect(d.next(false).?.eql(Key.sp(.backspace)));
    try t.expect(d.next(false).?.eql(Key.sp(.delete)));
    try t.expect(d.next(false).?.eql(Key.sp(.enter)));
    try t.expectEqual(@as(?Key, null), d.next(false));
    // A lone ESC waits, then flushes.
    try d.feed("\x1b");
    try t.expectEqual(@as(?Key, null), d.next(false));
    try t.expect(d.next(true).?.eql(Key.sp(.escape)));
    // A paste is one key, and a split sequence waits.
    try d.feed("\x1b[200~a\nb");
    try t.expectEqual(@as(?Key, null), d.next(false));
    try d.feed("\x1b[201~x");
    const p = d.next(false).?;
    try t.expectEqualStrings("a\nb", p.code.paste);
    try t.expect(d.next(false).?.eql(Key.ch('x')));
    // A split UTF-8 sequence waits.
    try d.feed("\xe4\xb8");
    try t.expectEqual(@as(?Key, null), d.next(false));
    try d.feed("\xad");
    try t.expect(d.next(false).?.eql(Key.ch(0x4E2D)));
}

/// Feeds `s` in two parts, cut at `cut`, and gives the events as text.
fn trace(a: std.mem.Allocator, s: []const u8, cut: usize) ![]u8 {
    var d = Decoder.init(a);
    defer d.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    for ([_][]const u8{ s[0..cut], s[cut..] }, 0..) |part, i| {
        try d.feed(part);
        while (d.event(i == 1)) |e| switch (e) {
            .key => |k| {
                if (k.shift) try out.writer.writeAll("S-");
                if (k.alt) try out.writer.writeAll("A-");
                if (k.ctrl) try out.writer.writeAll("C-");
                if (k.meta) try out.writer.writeAll("M-");
                switch (k.code) {
                    .char => |c| try out.writer.print("{u} ", .{c}),
                    .ctrl => |c| try out.writer.print("^{c} ", .{c}),
                    .special => |x| try out.writer.print("{t} ", .{x}),
                    .paste => |x| try out.writer.print("paste({s}) ", .{x}),
                }
            },
            .mouse => |m| try out.writer.print("{t}({d},{d},{d}) ", .{ m.action, m.button, m.x, m.y }),
            .focus => |f| try out.writer.print("focus({}) ", .{f}),
            .resize => |r| try out.writer.print("resize({d},{d}) ", .{ r.cols, r.rows }),
        };
    }
    return out.toOwnedSlice();
}

test "the decoder: each sequence, whole and cut at each byte" {
    const a = std.testing.allocator;
    const table = [_][2][]const u8{
        // Each new form gives the key of the old form.
        .{ "a\x1b[97u\x1b[27;1;97~", "a a a " },
        .{ "\x01\x1b[97;5u\x1b[27;5;97~", "^a ^a ^a " },
        .{ "A\x1b[97;2u\x1b[97:65;2u\x1b[27;2;65~", "A A A A " },
        .{ "!\x1b[49:33;2u\x1b[27;2;33~", "! ! ! " },
        .{ "\x1bx\x1b[120;3u\x1b[27;3;120~", "A-x A-x A-x " },
        .{ "\x00\x1b[32;5u", "^@ ^@ " },
        .{ "\r\x1b[13u\x1b[13;5u", "enter enter C-enter " },
        .{ "\t\x1b[9u\x1b[Z\x1b[9;2u\x1b[1;2Z", "tab tab shift_tab shift_tab shift_tab " },
        .{ "\x7f\x1b[127u\x1b[127;5u", "backspace backspace C-backspace " },
        .{ "\x1b[27u\x1b[97;1:3u\x1b[97;1:2u", "escape a " },
        .{ "\x1b[49;5u\x1b[97;9u\x1b[97;6u\x1b[0;;233u", "C-1 M-a S-^a \u{e9} " },
        .{ "\x1b[57399u\x1b[57414u\x1b[57376u\x1b[57441u\x1b[55296u\x1b[u", "0 enter f13 " },
        // The other keys.
        .{ "\x1b[A\x1bOA\x1b[1;5C\x1b[1;2P\x1b[1;8D", "up up C-right S-f1 S-A-C-left " },
        .{ "\x1bOP\x1b[11~\x1b[[A\x1b[15~\x1b[17~\x1b[24;5~\x1b[34~", "f1 f1 f1 f5 f6 C-f12 f20 " },
        .{ "\x1bOM\x1bOp\x1bOk", "enter 0 + " },
        .{ "\x1b\r\x1b\x7f\x1b\xc3\xa9\x1b\x1b[A", "A-enter A-backspace A-\u{e9} escape up " },
        // The other events.
        .{ "\x1b[<0;200;50M\x1b[<0;200;50m\x1b[<64;1;2M\x1b[<35;3;4M\x1b[<34;3;4M", "press(1,200,50) release(1,200,50) wheel(4,1,2) move(0,3,4) move(3,3,4) " },
        .{ "\x1b[M \xe8R\x1b[M#\xe8R\x1b[32;200;50M", "press(1,200,50) release(0,200,50) press(1,200,50) " },
        .{ "\x1b[I\x1b[O\x1b[48;24;80;0;0t", "focus(true) focus(false) resize(80,24) " },
        .{ "\x1b[200~a\x1b[A\x1b\r\x1b[201\x1b[201~x", "paste(a\x1b[A\x1b\r\x1b[201) x " },
        .{ "\x1b[200~\x1b[201~", "paste() " },
        // Broken and unknown sequences give no event, and the next key
        // stays.
        .{ "\x1b[1;\x1b[Ax", "up x " },
        .{ "\x1b[1;5\rx", "enter x " },
        .{ "\x1b[?1;2cx\x1b[12;40Rx\x1b[1$yx\x1b[99~x\x1b[201~x", "x x x x x " },
        .{ "\x1b[<0;0;0Mx\x1b[<;;Mx\x1b[<0;1Ax\x1b[99999999999999;5ux", "x x x x " },
        .{ "\x1b[1;1;1;1;1;1;1;1;1:1:1:1:1Ax", "up x " },
        .{ "\xff\xe4\xb8a\xc0\x80\xed\xa0\x80\xf0\x9f\x98\x80", "\u{fffd} \u{fffd} \u{fffd} a \u{fffd} \u{fffd} \u{fffd} \u{fffd} \u{fffd} \u{1f600} " },
    };
    for (table) |row| for (0..row[0].len + 1) |cut| {
        const got = try trace(a, row[0], cut);
        defer a.free(got);
        std.testing.expectEqualStrings(row[1], got) catch |e| {
            std.debug.print("cut {d}\n", .{cut});
            return e;
        };
    };
    // The end of the input with `flush`.
    for ([_][2][]const u8{
        .{ "\x1b", "escape " },         .{ "\x1b[", "A-[ " },   .{ "\x1bO", "A-O " },
        .{ "\x1b[1;5", "" },            .{ "\x1b[M !", "" },    .{ "\x1b[[", "" },
        .{ "\x1b[200~ab\x1b[201", "" }, .{ "a\xe4\xb8", "a " }, .{ "\x1b[" ++ &@as([300]u8, @splat('1')) ++ "x", "x " },
    }) |row| {
        const got = try trace(a, row[0], 0);
        defer a.free(got);
        try std.testing.expectEqualStrings(row[1], got);
    }
}

test "the decoder: random bytes end, and each byte is read" {
    var rng: std.Random.DefaultPrng = .init(1378);
    const r = rng.random();
    var d = Decoder.init(std.testing.allocator);
    defer d.deinit();
    const set = "\x1b\x1b[[O<;:0123456789MmuZ~ARt\r\x00\xe4\xb8\xff a";
    for (0..20_000) |_| {
        var b: [24]u8 = undefined;
        for (&b) |*c| c.* = if (r.uintLessThan(u8, 8) == 0) r.int(u8) else set[r.uintLessThan(usize, set.len)];
        try d.feed(b[0..r.uintAtMost(usize, b.len)]);
        while (d.event(r.boolean())) |_| {}
    }
    // The end of a paste ends each open sequence.
    try d.feed(paste_end ++ "\x1b");
    while (d.event(true)) |_| {}
    try std.testing.expect(!d.pending());
}
