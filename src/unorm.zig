//! The normal forms of Unicode (UAX #15) and the command `unicode` of
//! Tcl 9.1 (TIP 726): `unicode tonfc|tonfd|tonfkc|tonfkd ?-profile
//! PROFILE? STRING`.
//!
//! A string goes to a normal form in two or three steps:
//!
//! 1. Each code point is replaced by its full decomposition, the
//!    canonical one for NFD and NFC, the compatibility one for NFKD and
//!    NFKC. A syllable of Hangul decomposes by the rule of the standard
//!    into two or three jamo. The data is in src/ucd_norm.zig.
//! 2. Each run of code points with a combining class other than 0 is
//!    sorted by the class, with a stable sort: the canonical order.
//! 3. For NFC and NFKC, each code point after a starter (class 0) is
//!    joined to it when the pair has a composite, and no code point
//!    between them blocks it: one with class 0, or one with the same
//!    class or a higher class. Hangul jamo join by the rule.
//!
//! A surrogate half has no form: the profile `strict`, the default,
//! gives the error of `encoding convertto`, and `replace` puts U+FFFD
//! in its place.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const data = @import("ucd_norm.zig");
const ucd = @import("ucd.zig");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");

const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

pub const Form = enum { nfc, nfd, nfkc, nfkd };

// The constants of the syllables of Hangul (UAX #15 and chapter 3 of the
// standard).
const s_base: u21 = 0xAC00;
const l_base: u21 = 0x1100;
const v_base: u21 = 0x1161;
const t_base: u21 = 0x11A7;
const l_count = 19;
const v_count = 21;
const t_count = 28;
const n_count = v_count * t_count;
const s_count = l_count * n_count;

/// The canonical combining class of `c`.
pub fn class(c: u21) u8 {
    if (c >= data.class_end) return 0;
    const b: usize = data.class_blocks[c >> 7];
    return data.class_items[b * 128 + (c & 127)];
}

/// The full decomposition of `c`, or null when `c` has none.
fn decomposition(c: u21, compat: bool) ?[]const u21 {
    if (c >= data.dec_end) return null;
    const b: usize = data.dec_blocks[c >> 7];
    const e = data.dec_items[b * 128 + (c & 127)];
    if (e == 0) return null;
    const k = if (compat and data.compat[e] & 0xFF != 0) data.compat[e] else data.canon[e];
    const n = k & 0xFF;
    if (n == 0) return null;
    const start = k >> 8;
    return data.seq[start .. start + n];
}

/// The composite of the pair `a`, `b`, or null.
fn composite(a: u21, b: u21) ?u21 {
    // A syllable LV from a leading and a vowel jamo, and LVT from LV and
    // a trailing jamo.
    if (a >= l_base and a < l_base + l_count and b >= v_base and b < v_base + v_count)
        return s_base + ((a - l_base) * v_count + (b - v_base)) * t_count;
    if (a >= s_base and a < s_base + s_count and (a - s_base) % t_count == 0 and b > t_base and b < t_base + t_count)
        return a + (b - t_base);
    var lo: usize = 0;
    var hi: usize = data.pairs.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const p = data.pairs[mid];
        if (p[0] < a or (p[0] == a and p[1] < b)) lo = mid + 1 else hi = mid;
    }
    if (lo < data.pairs.len and data.pairs[lo][0] == a and data.pairs[lo][1] == b) return data.pairs[lo][2];
    return null;
}

/// Appends the full decomposition of `c` to `out`.
fn decompose(a: std.mem.Allocator, out: *std.ArrayList(u21), c: u21, compat: bool) !void {
    if (c >= s_base and c < s_base + s_count) {
        const i = c - s_base;
        try out.append(a, l_base + i / n_count);
        try out.append(a, v_base + (i % n_count) / t_count);
        if (i % t_count != 0) try out.append(a, t_base + i % t_count);
        return;
    }
    if (decomposition(c, compat)) |d| try out.appendSlice(a, d) else try out.append(a, c);
}

/// Sorts each run of code points with a class other than 0 by the class,
/// keeping the order of equal classes.
fn reorder(cps: []u21) void {
    var i: usize = 1;
    while (i < cps.len) : (i += 1) {
        const cc = class(cps[i]);
        if (cc == 0) continue;
        var j = i;
        while (j > 0) : (j -= 1) {
            const prev = class(cps[j - 1]);
            if (prev == 0 or prev <= cc) break;
            std.mem.swap(u21, &cps[j - 1], &cps[j]);
        }
    }
}

/// Joins the pairs of the canonical composition in place, and gives the
/// new length.
fn compose(cps: []u21) usize {
    if (cps.len == 0) return 0;
    var starter: ?usize = if (class(cps[0]) == 0) 0 else null;
    var last_class: u8 = class(cps[0]);
    var out: usize = 1;
    for (cps[1..]) |c| {
        const cc = class(c);
        if (starter) |s| {
            // A code point between the starter and `c` blocks the pair
            // when its class is 0 or not lower than the class of `c`.
            const blocked = out > s + 1 and (last_class == 0 or last_class >= cc);
            if (!blocked) {
                if (composite(cps[s], c)) |x| {
                    cps[s] = x;
                    continue;
                }
            }
        }
        if (cc == 0) starter = out;
        last_class = cc;
        cps[out] = c;
        out += 1;
    }
    return out;
}

/// The form `form` of the code points `cps`.
pub fn normalize(a: std.mem.Allocator, cps: []const u21, form: Form) ![]u21 {
    const compat = form == .nfkc or form == .nfkd;
    var out: std.ArrayList(u21) = .empty;
    try out.ensureTotalCapacity(a, cps.len);
    for (cps) |c| try decompose(a, &out, c, compat);
    reorder(out.items);
    if (form == .nfc or form == .nfkc) out.items.len = compose(out.items);
    return out.toOwnedSlice(a);
}

/// `unicode tonfc|tonfd|tonfkc|tonfkd ?-profile PROFILE? STRING` of Tcl
/// 9.1.
fn usageOf(it: *Interp, sub: anytype) Error {
    return switch (sub) {
        inline else => |x| it.wrongArgs("unicode " ++ @tagName(x) ++ " ?-profile PROFILE? STRING"),
    };
}

pub fn cmdUnicode(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("unicode subcommand ?arg ...?");
    const Sub = enum { tonfc, tonfd, tonfkc, tonfkd };
    const sub = try @import("tcl9.zig").pick(it, Sub, try it.str(argv[1]), .{ .code = "TCL LOOKUP SUBCOMMAND" });
    const args = argv[2..];
    var replace = false;
    if (args.len == 3) {
        const o = try it.str(args[0]);
        if (o.len == 0 or !std.mem.startsWith(u8, "-profile", o)) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", o }, "bad option \"{s}\": must be -profile", .{o});
        const p = try it.str(args[1]);
        if (std.mem.eql(u8, p, "replace")) {
            replace = true;
        } else if (!std.mem.eql(u8, p, "strict")) {
            return it.fail("Invalid value \"{s}\" supplied for option \"-profile\". Must be \"strict\" or \"replace\".", .{p});
        }
    } else if (args.len != 1) return usageOf(it, sub);
    const text = try it.str(args[args.len - 1]);
    const a = it.alloc();
    var cps: std.ArrayList(u21) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const n = ucd.next(text, i);
        i += n.len;
        var c = n.cp;
        if (c >= 0xD800 and c <= 0xDFFF) {
            if (!replace) {
                const at = cps.items.len;
                const code = try std.fmt.allocPrint(a, "TCL ENCODING ILLEGALSEQUENCE {d}", .{at});
                return it.failCode(code, "unexpected character at index {d}: 'U+{X:0>6}'", .{ at, c });
            }
            c = 0xFFFD;
        }
        try cps.append(a, c);
    }
    const form: Form = switch (sub) {
        .tonfc => .nfc,
        .tonfd => .nfd,
        .tonfkc => .nfkc,
        .tonfkd => .nfkd,
    };
    const res = try normalize(a, cps.items, form);
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, text.len);
    for (res) |c| {
        var buf: [4]u8 = undefined;
        try out.appendSlice(a, buf[0..ucd.encode(c, &buf)]);
    }
    return .{ .str = out.items };
}

fn nf(cps: []const u21, form: Form) ![]u21 {
    return normalize(std.testing.allocator, cps, form);
}

test "the normal forms of a few strings, as in UAX #15" {
    const a = std.testing.allocator;
    const cases = [_]struct { in: []const u21, form: Form, want: []const u21 }{
        // D with a dot below and a dot above, from the two orders.
        .{ .in = &.{ 0x1E0A, 0x0323 }, .form = .nfc, .want = &.{ 0x1E0C, 0x0307 } },
        .{ .in = &.{ 0x1E0A, 0x0323 }, .form = .nfd, .want = &.{ 0x44, 0x0323, 0x0307 } },
        // A horn (class 216) between blocks no mark of a lower class.
        .{ .in = &.{ 0x1E0A, 0x031B, 0x0323 }, .form = .nfc, .want = &.{ 0x1E0C, 0x031B, 0x0307 } },
        // Hangul.
        .{ .in = &.{0xAC01}, .form = .nfd, .want = &.{ 0x1100, 0x1161, 0x11A8 } },
        .{ .in = &.{ 0x1100, 0x1161, 0x11A8 }, .form = .nfc, .want = &.{0xAC01} },
        // Compatibility: the ligature fi and a circled 1.
        .{ .in = &.{ 0xFB01, 0x2460 }, .form = .nfkc, .want = &.{ 'f', 'i', '1' } },
        .{ .in = &.{ 0xFB01, 0x2460 }, .form = .nfc, .want = &.{ 0xFB01, 0x2460 } },
        // DZ with a caron (U+01C4).
        .{ .in = &.{ 0x01C4, 0x0323 }, .form = .nfkd, .want = &.{ 'D', 'Z', 0x0323, 0x030C } },
        // An excluded composite stays decomposed: U+0958.
        .{ .in = &.{0x0958}, .form = .nfc, .want = &.{ 0x0915, 0x093C } },
        .{ .in = &.{}, .form = .nfc, .want = &.{} },
    };
    for (cases) |c| {
        const got = try nf(c.in, c.form);
        defer a.free(got);
        try std.testing.expectEqualSlices(u21, c.want, got);
    }
}
