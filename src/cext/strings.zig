//! The string slots of the stubs table of Tcl 8.6: format and append,
//! the UTF-8 and `Tcl_UniChar` functions, the classes and the case maps
//! of characters, glob matches, backslashes, and the Unicode form of an
//! object. The native path (`stubs.zig`) and the WebAssembly path
//! (`wasm_stubs.zig`) use this one file.
//!
//! The text of Tcl is modified UTF-8: U+0000 is C0 80, and a byte that
//! does not start a whole sequence is one character with the value of
//! the byte. In Tcl 8.6 a `Tcl_UniChar` has 16 bits (`TCL_UTF_MAX` 3),
//! so a character above U+FFFF is a pair of surrogates in a
//! `Tcl_UniChar` array. In Tcl 9 a `Tcl_UniChar` is an `int` with the
//! whole code point (`abi.zig`). `format` of ztcl (`render` of `src/format.zig`) makes the text
//! of Tcl_Format, with the objects of the package as its arguments.
//! Tcl_ObjPrintf reads its C arguments by the conversions of the format
//! string, makes an object of each one, and gives them to the same
//! function. The Unicode form is the internal form of the type "string":
//! the `Tcl_UniChar` array of the text, with a 0 at the end.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const abi = @import("abi.zig");
const obj = @import("obj.zig");
const value = @import("../value.zig");
const format = @import("../format.zig");
const bigint = @import("../bigint.zig");
const tommath = @import("tommath.zig");
const ucd = @import("../ucd.zig");
const cmds = @import("../cmds.zig");
const parse = @import("parse.zig");
const wrap = @import("wrap.zig");
const model = @import("model.zig");

const Obj = obj.Obj;
const Interp = obj.Interp;
const DString = obj.DString;
const Value = value.Value;
const OK = obj.OK;
const ERROR = obj.ERROR;
const gpa = std.heap.c_allocator;
const panicText = obj.panicText;

pub const UniChar = abi.UniChar;
/// True when a `Tcl_UniChar` holds each code point, with no surrogates.
const wide = abi.version != .@"8.6";

/// The code point of a `Tcl_UniChar`: U+FFFD for a value out of range.
fn uniCp(c: UniChar) u21 {
    return if (c < 0 or c > 0x10FFFF) 0xFFFD else @intCast(c);
}

/// The slots of this file for the table builder of `table.zig`.
pub const slots = @This();

fn span(p: [*]const u8, length: abi.Size) []const u8 {
    return if (length < 0) std.mem.span(@as([*:0]const u8, @ptrCast(p))) else p[0..@intCast(length)];
}

// ---- Characters of modified UTF-8 ----

/// One character at the start of `s`, which is not empty: its code
/// point and its byte count.
const Char = struct { cp: u21, len: usize };

fn decode(s: []const u8) Char {
    if (s.len > 1 and s[0] == 0xC0 and s[1] == 0x80) return .{ .cp = 0, .len = 2 };
    const d = ucd.next(s, 0);
    return .{ .cp = d.cp, .len = d.len };
}

/// The byte count of the NUL-terminated text at `p`, at most `max`.
fn cLen(p: [*]const u8, max: usize) usize {
    var n: usize = 0;
    while (n < max and p[n] != 0) n += 1;
    return n;
}

/// One character of the NUL-terminated text at `p`. The bytes after a
/// 0 byte are not read.
fn decodeAt(p: [*]const u8) Char {
    return decode(p[0..@max(cLen(p, 4), 1)]);
}

/// Appends the `Tcl_UniChar` array of `s` to `out`.
fn toUni(out: *std.ArrayList(UniChar), s: []const u8) void {
    var i: usize = 0;
    while (i < s.len) {
        const d = decode(s[i..]);
        i += d.len;
        if (d.cp > 0xFFFF and !wide) {
            const v = d.cp - 0x10000;
            out.appendSlice(gpa, &.{ @intCast(0xD800 + (v >> 10)), @intCast(0xDC00 + (v & 0x3FF)) }) catch panicText("out of memory");
        } else out.append(gpa, @intCast(d.cp)) catch panicText("out of memory");
    }
}

/// Appends the text of the `Tcl_UniChar` array `u` to `out`.
fn fromUni(out: *std.ArrayList(u8), u: []const UniChar) void {
    var i: usize = 0;
    while (i < u.len) : (i += 1) {
        var cp: u21 = uniCp(u[i]);
        if (!wide and cp >= 0xD800 and cp < 0xDC00 and i + 1 < u.len and u[i + 1] >= 0xDC00 and u[i + 1] < 0xE000) {
            cp = 0x10000 + ((cp - 0xD800) << 10) + @as(u21, @intCast(u[i + 1] - 0xDC00));
            i += 1;
        }
        var b: [4]u8 = undefined;
        out.appendSlice(gpa, b[0..ucd.encodeTcl(cp, &b)]) catch panicText("out of memory");
    }
}

fn uniSpan(u: [*]const UniChar, length: abi.Size) []const UniChar {
    if (length >= 0) return u[0..@intCast(length)];
    var n: usize = 0;
    while (u[n] != 0) n += 1;
    return u[0..n];
}

pub const Tcl_NumUtfChars = wrap.tclSlot(model.num_utf_chars, .{});

pub fn Tcl_UtfToUniChar(src: [*]const u8, ch: *UniChar) callconv(.c) abi.Size {
    const d = decodeAt(src);
    if (d.cp > 0xFFFF and !wide) {
        // A character above U+FFFF has no one `Tcl_UniChar` of 16 bits:
        // the first byte stands for itself.
        ch.* = src[0];
        return 1;
    }
    ch.* = @intCast(d.cp);
    return @intCast(d.len);
}

pub fn Tcl_UniCharToUtf(ch: c_int, buf: [*]u8) callconv(.c) abi.Size {
    return @intCast(ucd.encodeTcl(if (ch < 0 or ch > 0x10FFFF) 0xFFFD else @intCast(ch), buf[0..4]));
}

pub fn Tcl_UniCharToUtfDString(u: [*]const UniChar, length: abi.Size, ds: *DString) callconv(.c) [*:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    fromUni(&out, uniSpan(u, length));
    obj.dsAppend(ds, out.items);
    return @ptrCast(ds.string);
}

/// `Tcl_Char16ToUtfDString` of Tcl 9 (ztcl#1362): UTF-16, with its
/// surrogate pairs, to UTF-8. A length of -1 is up to a zero unit.
pub fn Tcl_Char16ToUtfDString(u: ?[*]const u16, length: abi.Size, ds: *DString) callconv(.c) ?[*:0]u8 {
    const p = u orelse return null;
    var n: usize = 0;
    if (length >= 0) n = @intCast(length) else while (p[n] != 0) n += 1;
    const old: usize = @intCast(ds.length);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var cp: u21 = p[i];
        if (cp >= 0xD800 and cp < 0xDC00 and i + 1 < n and p[i + 1] >= 0xDC00 and p[i + 1] < 0xE000) {
            cp = 0x10000 + ((cp - 0xD800) << 10) + (p[i + 1] - 0xDC00);
            i += 1;
        }
        var b: [4]u8 = undefined;
        out.appendSlice(gpa, b[0..ucd.encodeTcl(cp, &b)]) catch panicText("out of memory");
    }
    obj.dsAppend(ds, out.items);
    return @ptrCast(ds.string + old);
}

pub fn Tcl_UtfToUniCharDString(src: [*]const u8, length: abi.Size, ds: *DString) callconv(.c) [*:0]UniChar {
    var u: std.ArrayList(UniChar) = .empty;
    defer u.deinit(gpa);
    toUni(&u, span(src, length));
    u.append(gpa, 0) catch panicText("out of memory");
    const bytes = std.mem.sliceAsBytes(u.items);
    // The array starts at an even offset of the string of the DString.
    const old: usize = @intCast(ds.length);
    const at = (old + 1) & ~@as(usize, 1);
    obj.dsReserve(ds, at + bytes.len);
    @memset(ds.string[old..at], 0);
    @memcpy(ds.string[at..][0..bytes.len], bytes);
    ds.length = @intCast(at + bytes.len - 2);
    return @ptrCast(@alignCast(ds.string + at));
}

pub fn Tcl_UniCharLen(u: [*]const UniChar) callconv(.c) abi.Size {
    return @intCast(uniSpan(u, -1).len);
}

pub fn Tcl_UniCharNcmp(a: [*]const UniChar, b: [*]const UniChar, n: c_ulong) callconv(.c) c_int {
    for (0..n) |i| if (a[i] != b[i]) return @as(c_int, a[i]) - @as(c_int, b[i]);
    return 0;
}

pub fn Tcl_UniCharNcasecmp(a: [*]const UniChar, b: [*]const UniChar, n: c_ulong) callconv(.c) c_int {
    for (0..n) |i| {
        if (a[i] == b[i]) continue;
        const x: c_int = ucd.toLower(uniCp(a[i]));
        const y: c_int = ucd.toLower(uniCp(b[i]));
        if (x != y) return x - y;
    }
    return 0;
}

/// The address of character `index` of the text at `src`.
fn atIndex(src: [*]const u8, index: abi.Size) [*]const u8 {
    var p = src;
    var k: c_int = 0;
    while (k < index) : (k += 1) p += decodeAt(p).len;
    return p;
}

pub fn Tcl_UtfAtIndex(src: [*]const u8, index: abi.Size) callconv(.c) [*]const u8 {
    return atIndex(src, index);
}

pub fn Tcl_UniCharAtIndex(src: [*]const u8, index: abi.Size) callconv(.c) UniChar {
    var ch: UniChar = 0;
    _ = Tcl_UtfToUniChar(atIndex(src, index), &ch);
    return ch;
}

pub fn Tcl_UtfCharComplete(src: [*]const u8, length: abi.Size) callconv(.c) c_int {
    if (length <= 0) return 0;
    const c = src[0];
    const need: c_int = if (c < 0xC0) 1 else if (c < 0xE0) 2 else if (c < 0xF0) 3 else if (c < 0xF8) 4 else 1;
    return @intFromBool(length >= need);
}

pub fn Tcl_UtfNext(src: [*]const u8) callconv(.c) [*]const u8 {
    if (wide) return utfNext9(src);
    if (src[0] == 0) return src;
    return src + decodeAt(src).len;
}

/// The bytes of the sequence that the byte `b` starts in Tcl 9: a trail
/// byte and a byte that starts no sequence of at most 4 bytes stand
/// for themselves.
fn seqLen9(b: u8) usize {
    return if (b < 0xC0) 1 else if (b < 0xE0) 2 else if (b < 0xF0) 3 else if (b < 0xF5) 4 else 1;
}

/// True when the lead byte `p[0]` and the trail byte `p[1]` start no
/// character of Tcl 9: an overlong form, other than C0 80 for U+0000,
/// or a code point above U+10FFFF.
fn badStart9(p: [*]const u8) bool {
    return switch (p[0]) {
        0xC0 => p[1] != 0x80,
        0xC1 => true,
        0xE0 => p[1] < 0xA0,
        0xF0 => p[1] < 0x90,
        0xF4 => p[1] >= 0x90,
        else => false,
    };
}

fn isTrail(b: u8) bool {
    return b & 0xC0 == 0x80;
}

/// Tcl_UtfNext of Tcl 9. The rules follow the cases of utf-6.* of
/// utf.test of Tcl 9.1.0. From a trail byte, the step goes over at most
/// three trail bytes. A lead byte with all its trail bytes is one
/// character, unless the form is not valid; a lead byte with too few
/// stands for itself.
fn utfNext9(src: [*]const u8) [*]const u8 {
    if (isTrail(src[0])) {
        var n: usize = 1;
        while (n < 3 and isTrail(src[n])) n += 1;
        return src + n;
    }
    const len = seqLen9(src[0]);
    var n: usize = 1;
    while (n < len) : (n += 1) {
        if (!isTrail(src[n])) return src + 1;
    }
    if (n == 1 or badStart9(src)) return src + 1;
    return src + n;
}

/// Tcl_UtfPrev of Tcl 9, by the cases of utf-7.* of utf.test of Tcl
/// 9.1.0. It goes back over at most four trail bytes to a lead byte. The
/// lead byte starts the character when its sequence has room for the
/// trail bytes seen, also when the sequence ends after `src`, and its
/// form is valid; else the character is the byte before `src`.
fn utfPrev9(src: [*]const u8, start: [*]const u8) [*]const u8 {
    if (@intFromPtr(src) <= @intFromPtr(start) + 1) return start;
    const fallback = src - 1;
    var look = fallback;
    var seen: usize = 0;
    while (true) {
        const b = look[0];
        if (b < 0x80) return fallback;
        if (b >= 0xC0) {
            if (seqLen9(b) < seen + 1) return fallback;
            if (seen > 0 and badStart9(look)) return fallback;
            return look;
        }
        seen += 1;
        if (look == start or seen >= 4) return fallback;
        look -= 1;
    }
}

pub fn Tcl_UtfPrev(src: [*]const u8, start: [*]const u8) callconv(.c) [*]const u8 {
    if (wide) return utfPrev9(src, start);
    if (@intFromPtr(src) <= @intFromPtr(start)) return src;
    // The start of the last whole character before `src`.
    var back: usize = 1;
    while (back <= 4 and @intFromPtr(src) - back >= @intFromPtr(start)) : (back += 1) {
        const p = src - back;
        if (p[0] & 0xC0 != 0x80) {
            if (p + decode(p[0..back]).len == src) return p;
            break;
        }
    }
    return src - 1;
}

pub fn Tcl_UtfFindFirst(src: [*]const u8, ch: c_int) callconv(.c) ?[*]const u8 {
    var p = src;
    while (true) {
        const d = decodeAt(p);
        if (d.cp == ch and !(p[0] == 0 and ch != 0)) return p;
        if (p[0] == 0) return null;
        p += d.len;
    }
}

pub fn Tcl_UtfFindLast(src: [*]const u8, ch: c_int) callconv(.c) ?[*]const u8 {
    var p = src;
    var last: ?[*]const u8 = null;
    while (true) {
        const d = decodeAt(p);
        if (d.cp == ch) last = p;
        if (p[0] == 0) return last;
        p += d.len;
    }
}

/// Maps each character of the NUL-terminated text at `src` with `f`, in
/// place, and gives the new byte count. A character whose map has more
/// bytes stays as it is.
fn mapCase(src: [*]u8, comptime f: fn (u21) u21, comptime first: ?fn (u21) u21) c_int {
    var r: usize = 0;
    var w: usize = 0;
    while (src[r] != 0) {
        const d = decodeAt(src + r);
        const m = if (first != null and r == 0) first.?(d.cp) else f(d.cp);
        var b: [4]u8 = undefined;
        const n = ucd.encodeTcl(m, &b);
        if (n <= d.len) {
            @memcpy(src[w..][0..n], b[0..n]);
            w += n;
        } else {
            std.mem.copyForwards(u8, src[w..][0..d.len], src[r..][0..d.len]);
            w += d.len;
        }
        r += d.len;
    }
    src[w] = 0;
    return @intCast(w);
}

fn lower(c: u21) u21 {
    return ucd.toLower(c);
}
fn upper(c: u21) u21 {
    return ucd.toUpper(c);
}
fn title(c: u21) u21 {
    return ucd.toTitle(c);
}
fn lowerAfterTitle(c: u21) u21 {
    return ucd.toLowerAfterTitle(c);
}

pub fn Tcl_UtfToLower(src: [*]u8) callconv(.c) abi.Size {
    return mapCase(src, lower, null);
}

pub fn Tcl_UtfToUpper(src: [*]u8) callconv(.c) abi.Size {
    return mapCase(src, upper, null);
}

pub fn Tcl_UtfToTitle(src: [*]u8) callconv(.c) abi.Size {
    return mapCase(src, lowerAfterTitle, title);
}

/// The order of the first `n` characters of `a` and `b`, by code point.
fn utfCompare(a0: [*]const u8, b0: [*]const u8, n: c_ulong, nocase: bool) c_int {
    var a = a0;
    var b = b0;
    var k: c_ulong = 0;
    while (k < n) : (k += 1) {
        const x = decodeAt(a);
        const y = decodeAt(b);
        var cx: c_int = @intCast(x.cp);
        var cy: c_int = @intCast(y.cp);
        if (a[0] == 0) cx = 0;
        if (b[0] == 0) cy = 0;
        if (cx != cy and nocase) {
            cx = ucd.toLower(@intCast(cx));
            cy = ucd.toLower(@intCast(cy));
        }
        if (cx != cy) return cx - cy;
        if (a[0] == 0) return 0;
        a += x.len;
        b += y.len;
    }
    return 0;
}

pub fn Tcl_UtfNcmp(a: [*]const u8, b: [*]const u8, n: c_ulong) callconv(.c) c_int {
    return utfCompare(a, b, n, false);
}

pub fn Tcl_UtfNcasecmp(a: [*]const u8, b: [*]const u8, n: c_ulong) callconv(.c) c_int {
    return utfCompare(a, b, n, true);
}

// ---- Classes and case maps ----

pub const Tcl_UniCharToLower = wrap.tclSlot(model.to_lower, .{});
pub const Tcl_UniCharToUpper = wrap.tclSlot(model.to_upper, .{});
pub const Tcl_UniCharToTitle = wrap.tclSlot(model.to_title, .{});
pub const Tcl_UniCharIsAlnum = wrap.tclSlot(model.is_alnum, .{});
pub const Tcl_UniCharIsAlpha = wrap.tclSlot(model.is_alpha, .{});
pub const Tcl_UniCharIsDigit = wrap.tclSlot(model.is_digit, .{});
pub const Tcl_UniCharIsLower = wrap.tclSlot(model.is_lower, .{});
pub const Tcl_UniCharIsUpper = wrap.tclSlot(model.is_upper, .{});
pub const Tcl_UniCharIsSpace = wrap.tclSlot(model.is_space, .{});
pub const Tcl_UniCharIsWordChar = wrap.tclSlot(model.is_word_char, .{});
pub const Tcl_UniCharIsControl = wrap.tclSlot(model.is_control, .{});
pub const Tcl_UniCharIsGraph = wrap.tclSlot(model.is_graph, .{});
pub const Tcl_UniCharIsPrint = wrap.tclSlot(model.is_print, .{});
pub const Tcl_UniCharIsPunct = wrap.tclSlot(model.is_punct, .{});

// ---- Matches, backslashes, and doubles ----

pub const Tcl_StringMatch = wrap.tclSlot(model.string_match, .{});
pub const Tcl_StringCaseMatch = wrap.tclSlot(model.string_case_match, .{});

pub fn Tcl_UniCharCaseMatch(s: [*]const UniChar, pattern: [*]const UniChar, nocase: c_int) callconv(.c) c_int {
    var a: std.ArrayList(u8) = .empty;
    defer a.deinit(gpa);
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(gpa);
    fromUni(&a, uniSpan(s, -1));
    fromUni(&b, uniSpan(pattern, -1));
    return @intFromBool(cmds.globMatch(b.items, a.items, nocase != 0));
}

pub fn Tcl_UtfBackslash(src: [*]const u8, read: ?*c_int, dst: [*]u8) callconv(.c) abi.Size {
    var n: usize = 0;
    var buf: [4]u8 = undefined;
    const len = parse.parseBackslash(src, cLen(src, 16), &n, &buf);
    @memcpy(dst[0..len], buf[0..len]);
    if (read) |r| r.* = @intCast(n);
    return @intCast(len);
}

pub fn Tcl_Backslash(src: [*]const u8, read: ?*c_int) callconv(.c) u8 {
    var buf: [4]u8 = undefined;
    const len: usize = @intCast(Tcl_UtfBackslash(src, read, &buf));
    var ch: UniChar = 0;
    _ = Tcl_UtfToUniChar(buf[0..len].ptr, &ch);
    return @truncate(@as(u32, @intCast(ch)));
}

/// `TCL_DOUBLE_SPACE` of `tcl.h`.
const double_space = 27;

pub fn Tcl_PrintDouble(_: ?*Interp, d: f64, dst: [*]u8) callconv(.c) void {
    var buf: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const s = value.formatDouble(fba.allocator(), d) catch unreachable;
    const n = @min(s.len, double_space - 1);
    @memcpy(dst[0..n], s[0..n]);
    dst[n] = 0;
}

// ---- The Unicode form of an object ----

const UniRep = struct {
    /// The characters and a 0 at the end.
    chars: std.ArrayList(UniChar) = .empty,
};

fn uniRep(o: *Obj) *UniRep {
    return @ptrCast(@alignCast(o.rep.two.p1.?));
}

fn freeUni(o: *Obj) callconv(.c) void {
    const r = uniRep(o);
    r.chars.deinit(gpa);
    gpa.destroy(r);
}

fn dupUni(src: *Obj, dst: *Obj) callconv(.c) void {
    const r = gpa.create(UniRep) catch panicText("out of memory");
    r.* = .{ .chars = uniRep(src).chars.clone(gpa) catch panicText("out of memory") };
    dst.rep = .{ .two = .{ .p1 = r, .p2 = null } };
    dst.typePtr = &string_type;
}

fn updateUni(o: *Obj) callconv(.c) void {
    const u = uniRep(o).chars.items;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    fromUni(&out, u[0 .. u.len - 1]);
    obj.setText(o, out.items);
}

/// The type of the Unicode form.
pub const string_type: obj.ObjType = .{ .name = "string", .free = &freeUni, .dup = &dupUni, .update = &updateUni, .set_from_any = null };

/// The Unicode form of `o`, made on demand.
fn uniOf(o: *Obj) []UniChar {
    if (o.typePtr != &string_type) {
        const r = gpa.create(UniRep) catch panicText("out of memory");
        r.* = .{};
        toUni(&r.chars, obj.text(o));
        r.chars.append(gpa, 0) catch panicText("out of memory");
        obj.shimmer(o, &string_type, .{ .two = .{ .p1 = r, .p2 = null } });
    }
    const u = uniRep(o).chars.items;
    return u[0 .. u.len - 1];
}

/// Sets `o` to the characters `u`: no text form until one is asked for.
fn setUni(o: *Obj, u: []const UniChar) void {
    obj.freeIntRep(o);
    obj.invalidate(o);
    const r = gpa.create(UniRep) catch panicText("out of memory");
    r.* = .{};
    r.chars.appendSlice(gpa, u) catch panicText("out of memory");
    r.chars.append(gpa, 0) catch panicText("out of memory");
    o.typePtr = &string_type;
    o.rep = .{ .two = .{ .p1 = r, .p2 = null } };
}

pub fn Tcl_NewUnicodeObj(u: [*]const UniChar, n: abi.Size) callconv(.c) *Obj {
    const o = obj.newObj();
    setUni(o, uniSpan(u, n));
    return o;
}

pub fn Tcl_SetUnicodeObj(o: *Obj, u: [*]const UniChar, n: abi.Size) callconv(.c) void {
    if (o.refCount > 1) panicText("Tcl_SetUnicodeObj called with shared object");
    setUni(o, uniSpan(u, n));
}

pub fn Tcl_GetUnicodeFromObj(o: *Obj, len: ?*abi.Size) callconv(.c) [*:0]UniChar {
    const u = uniOf(o);
    if (len) |l| l.* = @intCast(u.len);
    return @ptrCast(u.ptr);
}

pub fn Tcl_GetUnicode(o: *Obj) callconv(.c) [*:0]UniChar {
    return Tcl_GetUnicodeFromObj(o, null);
}

pub fn Tcl_GetUniChar(o: *Obj, index: abi.Size) callconv(.c) UniChar {
    const u = uniOf(o);
    // Tcl 9 gives -1 for an index outside the text, and Tcl 8.6 gives 0.
    if (index < 0 or index >= u.len) return if (wide) -1 else 0;
    return u[@intCast(index)];
}

pub fn Tcl_GetRange(o: *Obj, first: abi.Size, last: abi.Size) callconv(.c) *Obj {
    const u = uniOf(o);
    const f: usize = @intCast(@max(first, 0));
    const l: isize = @min(@as(isize, last), @as(isize, @intCast(u.len)) - 1);
    if (l < @as(isize, @intCast(f))) return obj.Tcl_NewObj();
    const r = obj.Tcl_NewObj();
    setUni(r, u[f..@intCast(l + 1)]);
    return r;
}

pub fn Tcl_AppendUnicodeToObj(o: *Obj, u: [*]const UniChar, n: abi.Size) callconv(.c) void {
    if (o.refCount > 1) panicText("Tcl_AppendUnicodeToObj called with shared object");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    fromUni(&out, uniSpan(u, n));
    obj.appendText(o, out.items);
}

// ---- Format and append ----

/// The objects of a package as the arguments of `format.render`.
const ObjArgs = struct {
    objv: []const *Obj,
    a: std.mem.Allocator,
    err: *Err,

    const Err = struct { msg: []const u8 = "", code: []const []const u8 = &.{} };
    pub const Fail = error{ Format, OutOfMemory };

    pub fn str(s: ObjArgs, k: usize) Fail![]const u8 {
        return obj.text(s.objv[k]);
    }
    pub fn gotText(s: ObjArgs, k: usize) Fail![]const u8 {
        return std.fmt.allocPrint(s.a, "\"{s}\"", .{obj.text(s.objv[k])});
    }
    pub fn gotTextNumber(s: ObjArgs, k: usize) Fail![]const u8 {
        return std.fmt.allocPrint(s.a, "\"{s}\"", .{obj.text(s.objv[k])});
    }
    /// A width or a precision: an int of C in Tcl 8.6, and 64 bits in
    /// Tcl 9.
    pub fn int(s: ObjArgs, k: usize) Fail!i64 {
        if (abi.version == .@"8.6") return s.char(k);
        return s.wide(k) orelse s.notInt(k);
    }
    /// The code of `%c`.
    pub fn char(s: ObjArgs, k: usize) Fail!i64 {
        var c: c_int = 0;
        if (obj.Tcl_GetIntFromObj(null, s.objv[k], &c) == OK) return c;
        const t = obj.text(s.objv[k]);
        if (s.wide(k) == null and !obj.isBignumText(t)) return if (abi.version == .@"8.6") s.failCode("TCL VALUE INTEGER", "expected integer but got \"{s}\"", .{t}) else s.notInt(k);
        return s.failWords(&.{ "ARITH", "IOVERFLOW", too_large }, too_large, .{});
    }
    /// An integer of more than 64 bits is its decimal text.
    pub fn intArg(s: ObjArgs, k: usize) Fail!Value {
        const o = s.objv[k];
        // `Tcl_GetWideIntFromObj` reads some of these integers as their
        // low 64 bits, so the check of the text is first.
        if (!obj.isInt(o) and obj.isBignumText(obj.text(o))) {
            var b = tommath.parseInteger(obj.text(o)) orelse return s.notInt(k);
            defer b.deinit();
            return .{ .str = b.toString(s.a, 10, .lower) catch return error.OutOfMemory };
        }
        return .{ .int = s.wide(k) orelse return s.notInt(k) };
    }
    fn wide(s: ObjArgs, k: usize) ?i64 {
        var w: i64 = 0;
        return if (obj.Tcl_GetWideIntFromObj(null, s.objv[k], &w) == OK) w else null;
    }
    fn notInt(s: ObjArgs, k: usize) Fail {
        return s.failCode("TCL VALUE NUMBER", "expected integer but got \"{s}\"", .{obj.text(s.objv[k])});
    }
    pub fn low64(_: ObjArgs, v: Value) Fail!i64 {
        if (v == .int) return v.int;
        var b = tommath.parseInteger(v.str) orelse return error.OutOfMemory;
        defer b.deinit();
        b.truncate(&b, .signed, 64) catch return error.OutOfMemory;
        return b.toInt(i64) catch unreachable;
    }
    pub fn nine(_: ObjArgs) bool {
        return abi.version != .@"8.6";
    }
    pub fn narrow(_: ObjArgs) bool {
        return abi.version == .@"9.1";
    }
    pub fn digits(s: ObjArgs, v: Value, base: u8, case: std.fmt.Case) Fail![]const u8 {
        var b = tommath.parseInteger(v.str) orelse return error.OutOfMemory;
        defer b.deinit();
        return bigint.inBase(s.a, &b, base, case);
    }
    pub fn number(s: ObjArgs, k: usize) Fail!?Value {
        var d: f64 = 0;
        if (obj.Tcl_GetDoubleFromObj(null, s.objv[k], &d) == OK) return .{ .double = d };
        // An integer of more than 64 bits in a base other than 10, and NaN.
        const t = obj.text(s.objv[k]);
        if (value.parseDouble(t)) |x| return .{ .double = x };
        if (!obj.isBignumText(t)) return null;
        return .{ .double = std.fmt.parseFloat(f64, (try s.intArg(k)).str) catch return null };
    }
    /// The padding of a C package uses no compute units.
    pub fn work(_: ObjArgs, _: usize) Fail!void {}
    /// `code` is the words of the error code with a blank between them.
    pub fn failCode(s: ObjArgs, comptime code: []const u8, comptime fmt: []const u8, args: anytype) Fail {
        const words = comptime words: {
            var list: []const []const u8 = &.{};
            var it = std.mem.tokenizeScalar(u8, code, ' ');
            while (it.next()) |w| list = list ++ .{w};
            break :words list;
        };
        return s.failWords(words, fmt, args);
    }
    fn failWords(s: ObjArgs, code: []const []const u8, comptime fmt: []const u8, args: anytype) Fail {
        s.err.* = .{ .msg = try std.fmt.allocPrint(s.a, fmt, args), .code = code };
        return error.Format;
    }
};

const too_large = "integer value too large to represent";

pub fn Tcl_AppendFormatToObj(ip: ?*Interp, o: *Obj, fmt: [*:0]const u8, objc: abi.Size, objv: ?[*]const *Obj) callconv(.c) c_int {
    if (o.refCount > 1) panicText("Tcl_AppendFormatToObj called with shared object");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var err: ObjArgs.Err = .{};
    const n: usize = @intCast(@max(objc, 0));
    const src: ObjArgs = .{ .objv = if (objv) |v| v[0..n] else &.{}, .a = arena.allocator(), .err = &err };
    const out = format.render(src, arena.allocator(), std.mem.span(fmt), n) catch |e| {
        if (e == error.OutOfMemory) panicText("out of memory");
        if (ip) |i| {
            obj.setResultText(i, err.msg);
            obj.setCodeWords(i, err.code);
        }
        return ERROR;
    };
    obj.appendText(o, out);
    return OK;
}

pub fn Tcl_Format(ip: ?*Interp, fmt: [*:0]const u8, objc: abi.Size, objv: ?[*]const *Obj) callconv(.c) ?*Obj {
    const o = obj.Tcl_NewObj();
    if (Tcl_AppendFormatToObj(ip, o, fmt, objc, objv) != OK) {
        obj.incr(o);
        obj.decr(o);
        return null;
    }
    return o;
}

/// Reads the C arguments of the conversions of `fmt` from `ap` into
/// objects, as `format` reads them: an int, a long, a long long, a
/// pointer, a double, or the text of a `char *`. The sizes of Tcl 9 add
/// the integers of C with other names, and `L` for an `mp_int *` or a
/// long double.
fn printfArgs(list: *std.ArrayList(*Obj), fmt_z: [*:0]const u8, ap: *obj.va.VaList) callconv(.c) void {
    const fmt = std.mem.span(fmt_z);
    const nine = abi.version != .@"8.6";
    var i: usize = 0;
    while (i < fmt.len) {
        if (fmt[i] != '%') {
            i += 1;
            continue;
        }
        i += 1;
        if (i < fmt.len and fmt[i] == '%') {
            i += 1;
            continue;
        }
        // An %n$ form names its arguments in order of use here too.
        var di = i;
        while (di < fmt.len and std.ascii.isDigit(fmt[di])) di += 1;
        if (di > i and di < fmt.len and fmt[di] == '$') i = di + 1;
        while (i < fmt.len and std.mem.indexOfScalar(u8, "-+ 0#", fmt[i]) != null) i += 1;
        if (i < fmt.len and fmt[i] == '*') {
            push(list, obj.Tcl_NewIntObj(obj.va.arg(ap, c_int)));
            i += 1;
        } else while (i < fmt.len and std.ascii.isDigit(fmt[i])) i += 1;
        var prec: ?usize = null;
        if (i < fmt.len and fmt[i] == '.') {
            i += 1;
            if (i < fmt.len and fmt[i] == '*') {
                const p = obj.va.arg(ap, c_int);
                push(list, obj.Tcl_NewIntObj(p));
                prec = @intCast(@max(p, 0));
                i += 1;
            } else {
                var p: usize = 0;
                while (i < fmt.len and std.ascii.isDigit(fmt[i])) : (i += 1) p = p *| 10 +| (fmt[i] - '0');
                prec = p;
            }
        }
        // A character that is no size and no conversion makes `format`
        // fail. The next conversion still reads its argument, which the
        // message shows.
        var size: CSize = .int;
        while (i < fmt.len) : (i += 1) {
            switch (fmt[i]) {
                'h' => {},
                'l' => size = if (size == .int) .long else .long_long,
                'j', 'q' => size = if (nine) .long_long else size,
                'z', 't' => size = if (nine) .pointer else size,
                'L' => size = if (nine) .big else size,
                'I' => if (nine) {
                    const rest = fmt[i + 1 ..];
                    size = if (std.mem.startsWith(u8, rest, "64")) .long_long else if (std.mem.startsWith(u8, rest, "32")) .int else .pointer;
                    if (size != .pointer) i += 2;
                },
                else => |c| if (std.mem.indexOfScalar(u8, if (nine) "scdiuoxXeEfgGpaA" else "scdiuoxXeEfgG", c) != null) break,
            }
        }
        if (i >= fmt.len) return;
        const conv = fmt[i];
        i += 1;
        switch (conv) {
            's' => {
                const p = obj.va.arg(ap, ?[*:0]const u8) orelse {
                    push(list, obj.Tcl_NewObj());
                    continue;
                };
                // With a precision, the text has at most that many bytes
                // and can end without a 0. A character that the
                // precision cuts is not part of it.
                push(list, obj.Tcl_NewStringObj(p, @intCast(if (prec) |n| wholeLen(p[0..cLen(p, n)]) else cLen(p, std.math.maxInt(usize)))));
            },
            'c' => push(list, intArgObj(ap, if (size == .big) .long_long else size, false)),
            'd', 'i' => push(list, intArgObj(ap, size, false)),
            'u', 'o', 'x', 'X' => push(list, intArgObj(ap, size, true)),
            'p' => push(list, obj.Tcl_NewWideIntObj(obj.va.arg(ap, isize))),
            else => push(list, obj.Tcl_NewDoubleObj(doubleArg(ap, size == .big) orelse return)),
        }
    }
}

const CSize = enum(c_int) { int, long, long_long, pointer, big };

/// The next argument as an integer object. An unsigned conversion keeps
/// the bits of the C type and adds no sign bits above them. `format`
/// prints a sign with `ll` only, so there the object has no sign.
fn intArgObj(ap: *obj.va.VaList, size: CSize, unsigned: bool) callconv(.c) *Obj {
    return switch (size) {
        .int => obj.Tcl_NewIntObj(obj.va.arg(ap, c_int)),
        .long => obj.Tcl_NewWideIntObj(if (unsigned) @bitCast(@as(u64, obj.va.arg(ap, c_ulong))) else obj.va.arg(ap, c_long)),
        .long_long => wideObj(obj.va.arg(ap, c_longlong), unsigned),
        .pointer => obj.Tcl_NewWideIntObj(if (unsigned) @bitCast(@as(u64, obj.va.arg(ap, usize))) else obj.va.arg(ap, isize)),
        .big => bigObj(obj.va.arg(ap, *const tommath.MpInt)),
    };
}

/// The length of `s` with no part of a character at its end.
fn wholeLen(s: []const u8) usize {
    var k = s.len;
    while (k > 0 and s.len - k < 3 and s[k - 1] & 0xC0 == 0x80) k -= 1;
    const tail = s.len - k;
    const need = if (k == 0) 1 else std.unicode.utf8ByteSequenceLength(s[k - 1]) catch 1;
    // The first byte of a character with fewer bytes than it needs, or a
    // byte that no character has.
    if (need > tail + 1) return k - 1;
    return if (tail >= need) s.len - 1 else s.len;
}

/// An integer object of `w`, or of its bits with no sign.
fn wideObj(w: i64, unsigned: bool) *Obj {
    if (!unsigned or w >= 0) return obj.Tcl_NewWideIntObj(w);
    var b: [24]u8 = undefined;
    return bignumObj(std.fmt.bufPrint(&b, "{d}", .{@as(u64, @bitCast(w))}) catch unreachable);
}

/// An integer object of the value of `v`.
fn bigObj(v: *const tommath.MpInt) *Obj {
    var b = tommath.load(v) catch panicText("out of memory");
    defer b.deinit();
    if (b.toInt(i64)) |w| return obj.Tcl_NewWideIntObj(w) else |_| {}
    const t = b.toString(gpa, 10, .lower) catch panicText("out of memory");
    defer gpa.free(t);
    return bignumObj(t);
}

fn bignumObj(t: []const u8) *Obj {
    const o = obj.Tcl_NewObj();
    obj.setBignumText(o, t);
    return o;
}

/// The next argument as a double, or null for a long double of a target
/// where this file cannot read it. The place of the
/// next argument is not known then. x86-64 has it in the 16 aligned bytes of
/// the stack, and Zig 0.17 cannot read it with `@cVaArg`.
inline fn doubleArg(ap: *obj.va.VaList, long: bool) ?f64 {
    if (!long or @bitSizeOf(c_longdouble) == 64) return obj.va.arg(ap, f64);
    if (obj.va.VaList != std.builtin.VaListX86_64) return null;
    const p: *align(16) c_longdouble = @ptrFromInt(std.mem.alignForward(usize, @intFromPtr(ap.overflow_arg_area), 16));
    ap.overflow_arg_area = @ptrFromInt(@intFromPtr(p) + 16);
    return @floatCast(p.*);
}

fn push(list: *std.ArrayList(*Obj), o: *Obj) void {
    obj.incr(o);
    list.append(gpa, o) catch panicText("out of memory");
}

fn appendPrintf(o: *Obj, fmt: [*:0]const u8, ap: *obj.va.VaList) void {
    var list: std.ArrayList(*Obj) = .empty;
    defer {
        for (list.items) |e| obj.decr(e);
        list.deinit(gpa);
    }
    printfArgs(&list, fmt, ap);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var err: ObjArgs.Err = .{};
    const src: ObjArgs = .{ .objv = list.items, .a = arena.allocator(), .err = &err };
    const out = format.render(src, arena.allocator(), std.mem.span(fmt), list.items.len) catch |e| {
        if (e == error.OutOfMemory) panicText("out of memory");
        // The message has the arguments as a list.
        const args = obj.Tcl_NewListObj(@intCast(list.items.len), list.items.ptr);
        obj.incr(args);
        defer obj.decr(args);
        const t = std.fmt.allocPrint(arena.allocator(), "Unable to format \"{s}\" with supplied arguments: {s}", .{ fmt, obj.text(args) }) catch panicText("out of memory");
        obj.appendText(o, t);
        return;
    };
    obj.appendText(o, out);
}

pub const Tcl_AppendPrintfToObj = if (obj.va.own) obj.va.Stub(2, "ztcl_va_AppendPrintfToObj").f else appendPrintfToObj;

fn appendPrintfToObj(o: *Obj, fmt: [*:0]const u8, ...) callconv(.c) void {
    if (o.refCount > 1) panicText("Tcl_AppendPrintfToObj called with shared object");
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    appendPrintf(o, fmt, &ap);
}

pub const Tcl_ObjPrintf = if (obj.va.own) obj.va.Stub(1, "ztcl_va_ObjPrintf").f else objPrintf;

fn objPrintf(fmt: [*:0]const u8, ...) callconv(.c) *Obj {
    const o = obj.Tcl_NewObj();
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    appendPrintf(o, fmt, &ap);
    return o;
}

/// The bodies of the variadic entry points of aarch64 Linux and x86-64
/// Windows (`va.zig`). The list comes in the form of `obj.VaArg`: its
/// address on aarch64 Linux, the list itself on Windows.
fn appendPrintfToObjVA(o: *Obj, fmt: [*:0]const u8, list: obj.VaArg) callconv(.c) void {
    if (o.refCount > 1) panicText("Tcl_AppendPrintfToObj called with shared object");
    var arg = list;
    appendPrintf(o, fmt, obj.vaList(&arg));
}

fn objPrintfVA(fmt: [*:0]const u8, list: obj.VaArg) callconv(.c) *Obj {
    const o = obj.Tcl_NewObj();
    var arg = list;
    appendPrintf(o, fmt, obj.vaList(&arg));
    return o;
}

comptime {
    if (obj.va.exports) {
        obj.va.exportBody(&appendPrintfToObjVA, "ztcl_va_AppendPrintfToObj");
        obj.va.exportBody(&objPrintfVA, "ztcl_va_ObjPrintf");
    }
}

pub fn Tcl_AppendLimitedToObj(o: *Obj, bytes: ?[*]const u8, length: abi.Size, limit: abi.Size, ellipsis: ?[*:0]const u8) callconv(.c) void {
    if (o.refCount > 1) panicText("Tcl_AppendLimitedToObj called with shared object");
    const s = if (bytes) |b| span(b, length) else "";
    const lim: usize = @intCast(@max(limit, 0));
    if (s.len <= lim) return obj.appendText(o, s);
    const e0 = if (ellipsis) |p| std.mem.span(p) else "...";
    // An ellipsis longer than the limit is cut to the limit.
    const e = e0[0..@min(e0.len, lim)];
    // The cut is at the start of the character of byte `limit - len(e)`.
    var cut = lim - e.len;
    while (cut > 0 and s[cut] & 0xC0 == 0x80) cut -= 1;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.appendSlice(gpa, s[0..cut]) catch panicText("out of memory");
    out.appendSlice(gpa, e) catch panicText("out of memory");
    obj.appendText(o, out.items);
}
