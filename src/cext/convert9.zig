//! The conversions of Tcl_ExternalToUtf and Tcl_UtfToExternal at the C
//! API levels of Tcl 9, for each encoding of ztcl: `utf-8`,
//! `identity`, `iso8859-1`, `ascii`, the forms of Unicode of
//! `encuni.zig` (UTF-16, UCS-2, UTF-32, and CESU-8), and the tables of
//! the `.enc` files of `enc.zig`.
//!
//! A conversion takes one character at a time. A step reads the bytes of
//! one character and gives the character, the bytes of an escape
//! sequence with no character, a character that is not complete yet, or
//! bytes that are not valid. The loop then applies the rules of Tcl 9:
//!
//! - A character that is not complete stops the conversion with
//!   TCL_CONVERT_MULTIBYTE, unless TCL_ENCODING_END is set: then its
//!   bytes are not valid.
//! - Bytes that are not valid, and a character that the target encoding
//!   does not have, follow the profile. `strict`, the default, stops
//!   with TCL_CONVERT_SYNTAX or TCL_CONVERT_UNKNOWN. `replace` gives
//!   U+FFFD, or the fallback byte of the encoding. `tcl8` gives the
//!   character of the byte, as Tcl 8.6 did.
//! - The text of Tcl is modified UTF-8: U+0000 is C0 80. A character of
//!   UTF-8 needs `TCL_UTF_MAX` (4) bytes of free space, as in Tcl. A
//!   character of another encoding needs its own bytes. With too little
//!   space, the conversion stops with TCL_CONVERT_NOSPACE.
//! - With TCL_ENCODING_CHAR_LIMIT, the conversion stops after the count
//!   of characters in `*dstCharsPtr`.
//! - The state of an escape-driven encoding is the index of its current
//!   table. TCL_ENCODING_START starts at the first table.
//!
//! The rules follow the tests of `utfext.test` of Tcl 9.1.0, and the
//! profiles follow `encoding convertfrom` and `convertto` of ztcl
//! (`enc.zig`).
//!
//! The C API of Tcl 8.6 uses the same conversions with the rules of Tcl
//! 8.6.16, where `TCL_UTF_MAX` is 3 and a `Tcl_UniChar` has 16 bits:
//!
//! - The profile is `tcl8`, or `strict` with TCL_ENCODING_STOPONERROR.
//!   The character of a bad byte is the byte itself, not the cp1252 one.
//! - A character above U+FFFF is two characters of text: the forms of
//!   its two surrogate halves, each with `TCL_UTF_MAX` bytes of free
//!   space. External UTF-8 C0 80 and a surrogate half are characters.
//! - `unicode` gives one character for each unit of 16 bits.
//! - A character that is not complete stops with TCL_CONVERT_MULTIBYTE
//!   under TCL_ENCODING_STOPONERROR, also with TCL_ENCODING_END.
//! - Text to UTF-8 writes a character only when the free space is more
//!   than `TCL_UTF_MAX` bytes.
//!
//! The WebAssembly path of C packages has no tables: the tables need an
//! interp of ztcl, and a package there has its own memory.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const abi = @import("abi.zig");
const enc = @import("../enc.zig");
const encuni = @import("../encuni.zig");
const ucd = @import("../ucd.zig");
const Interp = @import("../interp/interp.zig").Interp;

pub const START: c_int = 0x01;
pub const END: c_int = 0x02;
pub const STOPONERROR: c_int = 0x04;
pub const NO_TERMINATE: c_int = 0x08;
pub const CHAR_LIMIT: c_int = 0x10;
/// The profile bits of the flags of Tcl 9.
pub const PROFILE_MASK: c_int = @bitCast(@as(u32, 0xFF000000));
pub const PROFILE_TCL8: c_int = 0x01000000;
pub const PROFILE_STRICT: c_int = 0x02000000;
pub const PROFILE_REPLACE: c_int = 0x03000000;

pub const OK: c_int = 0;
pub const MULTIBYTE: c_int = -1;
pub const SYNTAX: c_int = -2;
pub const UNKNOWN: c_int = -3;
pub const NOSPACE: c_int = -4;

/// The rules of the C API of Tcl 8.6.
const tcl86 = abi.version == .@"8.6";
/// `TCL_UTF_MAX` of the C API level.
const utf_max: usize = if (tcl86) 3 else 4;
/// The tables of the `.enc` files, which the WebAssembly path does not
/// have.
const tables_on = !@import("api.zig").stubs_module;

/// An encoding of ztcl for the C API.
pub const Kind = union(enum) {
    utf8,
    identity,
    latin1,
    ascii,
    form: encuni.Form,
    table: enc.Encoding,
};

const Profile = enum { strict, replace, tcl8 };

fn profileOf(flags: c_int) Profile {
    if (tcl86) return if (flags & STOPONERROR != 0) .strict else .tcl8;
    return switch (flags & PROFILE_MASK) {
        PROFILE_TCL8 => .tcl8,
        PROFILE_REPLACE => .replace,
        else => .strict,
    };
}

/// The interp that holds the tables of the `.enc` files. No script runs
/// in it, so it never collects.
var tables: ?*Interp = null;
var tables_lock: std.atomic.Mutex = .unlocked;

fn lockTables() void {
    while (!tables_lock.tryLock()) {}
}

fn tableInterp() ?*Interp {
    if (tables) |t| return t;
    const it = std.heap.c_allocator.create(Interp) catch return null;
    it.init(std.heap.c_allocator) catch {
        std.heap.c_allocator.destroy(it);
        return null;
    };
    tables = it;
    return it;
}

/// The kind of the encoding `name`, or null when ztcl has no such
/// encoding.
pub fn kindOf(name: []const u8) ?Kind {
    const eql = std.mem.eql;
    if (eql(u8, name, "utf-8")) return .utf8;
    if (eql(u8, name, "identity") or eql(u8, name, "binary")) return .identity;
    if (eql(u8, name, "iso8859-1")) return .latin1;
    if (eql(u8, name, "ascii")) return .ascii;
    if (encuni.form(name)) |f| return .{ .form = f };
    if (!tables_on) return null;
    lockTables();
    defer tables_lock.unlock();
    const it = tableInterp() orelse return null;
    const e = (enc.lookup(it, name) catch return null) orelse return null;
    return .{ .table = e };
}

/// The bytes of the terminator of text in the encoding.
pub fn nullSize(k: Kind) usize {
    return switch (k) {
        .form => |f| switch (f.unit) {
            .utf16, .ucs2 => 2,
            .utf32 => 4,
            .cesu8 => 1,
        },
        // A double-byte table ends its text with two NULs, as Tcl.
        .table => |e| switch (e) {
            .table => |t| if (t.lead[0]) 2 else 1,
            else => 1,
        },
        else => 1,
    };
}

pub const Got = struct { rc: c_int = OK, read: usize = 0, wrote: usize = 0, chars: usize = 0 };

/// One step of the input. `bad` is bytes that are not valid: `tcl8` is
/// the character of the profile `tcl8`, or null for U+FFFD.
const Step = union(enum) {
    char: struct { cp: u21, len: usize },
    shift: usize,
    more,
    /// A high surrogate half of CESU-8 at the end, before its pair.
    pending: u21,
    bad: struct { len: usize, tcl8: ?u21 },
};

/// A UTF-8 form at the start of `s`: its code point and length, null for
/// bytes that are not a form, or `more` for the start of a form that
/// `s` cuts. `surrogates` takes the three-byte forms of surrogate halves.
const Utf8 = union(enum) { char: struct { cp: u21, len: usize }, more, none };

fn utf8At(s: []const u8, surrogates: bool) Utf8 {
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return .none;
    for (s[1..@min(n, s.len)]) |b| if (b & 0xC0 != 0x80) return .none;
    if (n > s.len) return .more;
    const cp = (if (surrogates) std.unicode.wtf8Decode(s[0..n]) else std.unicode.utf8Decode(s[0..n])) catch return .none;
    return .{ .char = .{ .cp = cp, .len = n } };
}

fn unitAt(s: []const u8, le: bool, size: usize) u32 {
    var v: u32 = 0;
    var k: usize = 0;
    while (k < size) : (k += 1) v = (v << 8) | s[if (le) size - 1 - k else k];
    return v;
}

/// One step of the external text `s` (not empty) in the encoding `k`.
fn stepIn(k: Kind, st: *enc.State, s: []const u8) Step {
    switch (k) {
        .utf8 => {
            if (tcl86) {
                if (s[0] == 0xC0 and s.len >= 2 and s[1] == 0x80) return .{ .char = .{ .cp = 0, .len = 2 } };
                return switch (utf8At(s, true)) {
                    .char => |c| .{ .char = .{ .cp = c.cp, .len = c.len } },
                    .more => .more,
                    .none => .{ .bad = .{ .len = 1, .tcl8 = s[0] } },
                };
            }
            // An external NUL is a character.
            return switch (utf8At(s, false)) {
                .char => |c| .{ .char = .{ .cp = c.cp, .len = c.len } },
                .more => .more,
                .none => .{ .bad = .{ .len = 1, .tcl8 = encuni.tcl8Byte(s[0]) } },
            };
        },
        .identity, .latin1 => return .{ .char = .{ .cp = s[0], .len = 1 } },
        .ascii => return if (s[0] < 0x80) .{ .char = .{ .cp = s[0], .len = 1 } } else .{ .bad = .{ .len = 1, .tcl8 = s[0] } },
        .form => |f| switch (f.unit) {
            .utf16, .ucs2 => {
                if (s.len < 2) return .more;
                const u: u21 = @intCast(unitAt(s, f.le, 2));
                if (tcl86) return .{ .char = .{ .cp = u, .len = 2 } };
                if (u >= 0xD800 and u < 0xDC00) {
                    if (s.len < 4) return .more;
                    const lo: u21 = @intCast(unitAt(s[2..], f.le, 2));
                    if (lo >= 0xDC00 and lo < 0xE000) return .{ .char = .{ .cp = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00), .len = 4 } };
                    return .{ .bad = .{ .len = 2, .tcl8 = u } };
                }
                if (u >= 0xDC00 and u < 0xE000) return .{ .bad = .{ .len = 2, .tcl8 = u } };
                return .{ .char = .{ .cp = u, .len = 2 } };
            },
            .utf32 => {
                if (s.len < 4) return .more;
                const v = unitAt(s, f.le, 4);
                if (v > 0x10FFFF) return .{ .bad = .{ .len = 4, .tcl8 = null } };
                if (v >= 0xD800 and v < 0xE000) return .{ .bad = .{ .len = 4, .tcl8 = @intCast(v) } };
                return .{ .char = .{ .cp = @intCast(v), .len = 4 } };
            },
            .cesu8 => {
                return switch (utf8At(s, true)) {
                    .more => .more,
                    .none => .{ .bad = .{ .len = 1, .tcl8 = encuni.tcl8Byte(s[0]) } },
                    .char => |c| blk: {
                        // A character above U+FFFF has the forms of its two
                        // surrogate halves.
                        if (c.len == 4) break :blk .{ .bad = .{ .len = 1, .tcl8 = encuni.tcl8Byte(s[0]) } };
                        if (c.cp >= 0xD800 and c.cp < 0xDC00) {
                            if (s.len == 3) break :blk .{ .pending = c.cp };
                            switch (utf8At(s[3..], true)) {
                                .more => break :blk .more,
                                .char => |lo| if (lo.len == 3 and lo.cp >= 0xDC00 and lo.cp < 0xE000)
                                    break :blk .{ .char = .{ .cp = 0x10000 + ((c.cp - 0xD800) << 10) + (lo.cp - 0xDC00), .len = 6 } },
                                .none => {},
                            }
                        }
                        break :blk .{ .char = .{ .cp = c.cp, .len = c.len } };
                    },
                };
            },
        },
        .table => |e| switch (e) {
            // `kindOf` gives these two as `form`.
            .utf16, .wide => unreachable,
            .table => |t| {
                const b = s[0];
                if (t.lead[b]) {
                    if (s.len < 2) return .more;
                    const ch = t.toChar(b, s[1]);
                    if (ch != 0) return .{ .char = .{ .cp = ch, .len = 2 } };
                    return .{ .bad = .{ .len = 1, .tcl8 = b } };
                }
                const ch = t.toChar(0, b);
                if (ch == 0 and b != 0) return .{ .bad = .{ .len = 1, .tcl8 = b } };
                return .{ .char = .{ .cp = ch, .len = 1 } };
            },
            .escape => |x| {
                const b = s[0];
                if (x.lead[b]) {
                    var partial = false;
                    if (x.init.len > 0 and std.mem.startsWith(u8, s, x.init)) return .{ .shift = x.init.len };
                    if (x.final.len > 0 and std.mem.startsWith(u8, s, x.final)) return .{ .shift = x.final.len };
                    if (std.mem.startsWith(u8, x.init, s) or std.mem.startsWith(u8, x.final, s)) partial = true;
                    for (x.subs, 0..) |sub, n| {
                        if (sub.seq.len > 0 and std.mem.startsWith(u8, s, sub.seq)) {
                            st.sub = n;
                            return .{ .shift = sub.seq.len };
                        }
                        if (std.mem.startsWith(u8, sub.seq, s)) partial = true;
                    }
                    if (partial) return .more;
                    return .{ .bad = .{ .len = 1, .tcl8 = null } };
                }
                const t = subTable(x, st.sub) orelse return .{ .bad = .{ .len = 1, .tcl8 = null } };
                if (t.lead[b]) {
                    if (s.len < 2) return .more;
                    const ch = t.toChar(b, s[1]);
                    if (ch == 0) return .{ .bad = .{ .len = 2, .tcl8 = null } };
                    return .{ .char = .{ .cp = ch, .len = 2 } };
                }
                const ch = t.toChar(0, b);
                if (ch == 0 and b != 0) return .{ .bad = .{ .len = 1, .tcl8 = null } };
                return .{ .char = .{ .cp = ch, .len = 1 } };
            },
        },
    }
}

fn subTable(x: *enc.Escape, n: usize) ?*const enc.Table {
    if (!tables_on) return null;
    lockTables();
    defer tables_lock.unlock();
    const it = tableInterp() orelse return null;
    return enc.subTable(it, x, n) catch null;
}

/// External text to the text of Tcl.
pub fn toUtf(k: Kind, src: []const u8, flags: c_int, state: ?*usize, dst: []u8, max_chars: usize) Got {
    var g: Got = .{};
    const profile = profileOf(flags);
    var st: enc.State = .{ .sub = if (flags & START != 0 or state == null) 0 else state.?.* };
    defer if (state) |p| {
        p.* = st.sub;
    };
    while (g.read < src.len) {
        if (g.chars >= max_chars) break;
        const rest = src[g.read..];
        var buf: [8]u8 = undefined;
        var out: []const u8 = undefined;
        var used: usize = 0;
        switch (stepIn(k, &st, rest)) {
            .shift => |n| {
                g.read += n;
                continue;
            },
            .char => |c| {
                // `identity` of Tcl 8.6 copies the bytes.
                out = if (tcl86 and k == .identity) rest[0..1] else if (tcl86 and c.cp > 0xFFFF) halves(c.cp, &buf) else buf[0..ucd.encodeTcl(c.cp, buf[0..4])];
                used = c.len;
            },
            .pending => |cp| {
                // A high surrogate half of CESU-8 waits for its pair with
                // no error, as in Tcl.
                if (flags & END == 0) break;
                if (profile == .strict) {
                    g.rc = SYNTAX;
                    break;
                }
                out = buf[0..ucd.encodeTcl(if (profile == .tcl8) cp else 0xFFFD, buf[0..4])];
                used = 3;
            },
            .more => {
                if (flags & END == 0 or (tcl86 and profile == .strict)) {
                    g.rc = MULTIBYTE;
                    break;
                }
                if (profile == .strict) {
                    g.rc = SYNTAX;
                    break;
                }
                out = buf[0..ucd.encodeTcl(if (profile == .tcl8) tcl8Of(k, rest[0]) else 0xFFFD, buf[0..4])];
                used = moreLen(k, rest);
            },
            .bad => |b| {
                if (profile == .strict) {
                    g.rc = SYNTAX;
                    break;
                }
                out = buf[0..ucd.encodeTcl(if (profile == .tcl8) (b.tcl8 orelse 0xFFFD) else 0xFFFD, buf[0..4])];
                used = b.len;
            },
        }
        // Each character of the text needs TCL_UTF_MAX bytes of free
        // space. The two halves of Tcl 8.6 are two characters.
        const count: usize = if (tcl86 and out.len == 6) 2 else 1;
        if (dst.len - g.wrote < utf_max * count) {
            g.rc = NOSPACE;
            break;
        }
        @memcpy(dst[g.wrote..][0..out.len], out);
        g.wrote += out.len;
        g.read += used;
        g.chars += count;
    }
    return g;
}

/// The text of Tcl 8.6 for a character above U+FFFF: the forms of its
/// two surrogate halves.
fn halves(cp: u21, buf: *[8]u8) []const u8 {
    const v = cp - 0x10000;
    _ = ucd.encodeTcl(@intCast(0xD800 + (v >> 10)), buf[0..4]);
    _ = ucd.encodeTcl(@intCast(0xDC00 + (v & 0x3FF)), buf[3..7]);
    return buf[0..6];
}

/// The character of the profile `tcl8` for a cut form at the end.
fn tcl8Of(k: Kind, b: u8) u21 {
    return switch (k) {
        .utf8 => if (tcl86) b else encuni.tcl8Byte(b),
        .form => |f| if (f.unit == .cesu8) encuni.tcl8Byte(b) else 0xFFFD,
        .table => |e| if (e == .escape) 0xFFFD else b,
        else => b,
    };
}

/// The bytes of a cut form at the end that one replacement character
/// takes: the first byte of UTF-8 and of a table, else all of them.
fn moreLen(k: Kind, rest: []const u8) usize {
    return switch (k) {
        .utf8 => 1,
        .form => |f| if (f.unit == .cesu8) 1 else rest.len,
        .table => |e| if (e == .escape) rest.len else 1,
        else => rest.len,
    };
}

/// The text of Tcl to external text.
pub fn fromUtf(k: Kind, src: []const u8, flags: c_int, state: ?*usize, dst: []u8) Got {
    var g: Got = .{};
    const profile = profileOf(flags);
    var st: enc.State = .{ .sub = if (flags & START != 0 or state == null) 0 else state.?.*, .started = flags & START == 0 };
    defer if (state) |p| {
        p.* = st.sub;
    };
    var buf: [16]u8 = undefined;
    // The first bytes of an escape-driven encoding.
    if (k == .table and k.table == .escape and !st.started) {
        const x = k.table.escape;
        st.started = true;
        if (x.init.len > dst.len) return .{ .rc = NOSPACE };
        @memcpy(dst[0..x.init.len], x.init);
        g.wrote = x.init.len;
    }
    while (g.read < src.len) {
        const rest = src[g.read..];
        var cp: u21 = undefined;
        var used: usize = undefined;
        if (k == .identity) {
            cp = rest[0];
            used = 1;
        } else if (rest[0] == 0xC0 and rest.len >= 2 and rest[1] == 0x80) {
            cp = 0;
            used = 2;
        } else switch (utf8At(rest, true)) {
            .char => |c| {
                cp = c.cp;
                used = c.len;
            },
            .more => {
                if (flags & END == 0) {
                    g.rc = MULTIBYTE;
                    break;
                }
                cp = rest[0];
                used = 1;
            },
            .none => {
                cp = rest[0];
                used = 1;
            },
        }
        const out = encodeChar(k, &st, cp, profile, &buf) orelse {
            g.rc = UNKNOWN;
            break;
        };
        // At Tcl 8.6, a character of UTF-8 goes in only while the free
        // space is more than TCL_UTF_MAX bytes.
        const need = if (tcl86 and k == .utf8) utf_max + 1 else out.len;
        if (dst.len - g.wrote < need) {
            g.rc = NOSPACE;
            break;
        }
        @memcpy(dst[g.wrote..][0..out.len], out);
        g.wrote += out.len;
        g.read += used;
        // A character above U+FFFF is two units of `unicode` at Tcl 8.6.
        g.chars += if (tcl86 and k == .form and cp > 0xFFFF) 2 else 1;
    }
    // The end of an escape-driven encoding goes back to its first table.
    if (g.rc == OK and flags & END != 0 and k == .table and k.table == .escape) {
        const x = k.table.escape;
        var tail: std.ArrayList(u8) = .empty;
        defer tail.deinit(std.heap.c_allocator);
        if (st.sub != 0) tail.appendSlice(std.heap.c_allocator, x.subs[0].seq) catch return .{ .rc = NOSPACE };
        tail.appendSlice(std.heap.c_allocator, x.final) catch return .{ .rc = NOSPACE };
        if (dst.len - g.wrote < tail.items.len) {
            g.rc = NOSPACE;
        } else {
            @memcpy(dst[g.wrote..][0..tail.items.len], tail.items);
            g.wrote += tail.items.len;
            st.sub = 0;
        }
    }
    return g;
}

/// The bytes of `cp` in the encoding, or null when the encoding has no
/// such character and the profile is `strict`.
fn encodeChar(k: Kind, st: *enc.State, cp: u21, profile: Profile, buf: *[16]u8) ?[]const u8 {
    switch (k) {
        .utf8 => {
            var b: [4]u8 = undefined;
            const n = ucd.encode(cp, &b);
            @memcpy(buf[0..n], b[0..n]);
            return buf[0..n];
        },
        .identity => {
            buf[0] = @intCast(cp & 0xFF);
            return buf[0..1];
        },
        .latin1, .ascii => {
            const limit: u21 = if (k == .ascii) 0x7F else 0xFF;
            if (cp > limit) {
                if (profile == .strict) return null;
                buf[0] = '?';
            } else buf[0] = @intCast(cp);
            return buf[0..1];
        },
        .form => |f| switch (f.unit) {
            .utf16, .ucs2 => {
                if (cp > 0xFFFF) {
                    if (f.unit == .ucs2) {
                        if (profile == .strict) return null;
                        putUnit(buf[0..2], f.le, 0xFFFD);
                        return buf[0..2];
                    }
                    const v = cp - 0x10000;
                    putUnit(buf[0..2], f.le, 0xD800 + (v >> 10));
                    putUnit(buf[2..4], f.le, 0xDC00 + (v & 0x3FF));
                    return buf[0..4];
                }
                putUnit(buf[0..2], f.le, cp);
                return buf[0..2];
            },
            .utf32 => {
                putUnit(buf[0..4], f.le, cp);
                return buf[0..4];
            },
            .cesu8 => {
                var b: [4]u8 = undefined;
                if (cp > 0xFFFF) {
                    const v = cp - 0x10000;
                    _ = ucd.encode(@intCast(0xD800 + (v >> 10)), &b);
                    @memcpy(buf[0..3], b[0..3]);
                    _ = ucd.encode(@intCast(0xDC00 + (v & 0x3FF)), &b);
                    @memcpy(buf[3..6], b[0..3]);
                    return buf[0..6];
                }
                const n = if (cp == 0) blk: {
                    buf[0] = 0;
                    break :blk 1;
                } else ucd.encode(cp, &b);
                if (cp != 0) @memcpy(buf[0..n], b[0..n]);
                return buf[0..n];
            },
        },
        .table => |e| switch (e) {
            // `kindOf` gives these two as `form`.
            .utf16, .wide => unreachable,
            .table => |t| {
                var word = t.fromChar(cp);
                if (word == 0 and cp != 0) {
                    if (profile == .strict) return null;
                    word = t.fallback;
                }
                return putWord(t, word, buf, 0);
            },
            .escape => |x| {
                var n: usize = 0;
                const cur = subTable(x, st.sub) orelse return null;
                var word = cur.fromChar(cp);
                var t = cur;
                if (word == 0 and cp != 0) {
                    var hit: ?usize = null;
                    for (0..x.subs.len) |sk| {
                        const tk = subTable(x, sk) orelse continue;
                        const w = tk.fromChar(cp);
                        if (w != 0) {
                            hit = sk;
                            word = w;
                            t = tk;
                            break;
                        }
                    }
                    if (hit) |sk| {
                        if (sk != st.sub) {
                            const seq = x.subs[sk].seq;
                            @memcpy(buf[0..seq.len], seq);
                            n = seq.len;
                            st.sub = sk;
                        }
                    } else {
                        if (profile == .strict) return null;
                        word = cur.fallback;
                    }
                }
                return putWord(t, word, buf, n);
            },
        },
    }
}

fn putWord(t: *const enc.Table, word: u16, buf: *[16]u8, at: usize) []const u8 {
    var n = at;
    if (t.lead[word >> 8]) {
        buf[n] = @intCast(word >> 8);
        n += 1;
    }
    buf[n] = @truncate(word);
    return buf[0 .. n + 1];
}

fn putUnit(out: []u8, le: bool, v: u21) void {
    var k: usize = 0;
    while (k < out.len) : (k += 1) {
        const shift: u5 = @intCast(8 * (if (le) k else out.len - 1 - k));
        out[k] = @intCast((@as(u32, v) >> shift) & 0xFF);
    }
}
