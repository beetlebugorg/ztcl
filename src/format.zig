//! The `format` command: the conversions of C `printf` that Tcl has.
//!
//! Conversions: d i u x X o b c s f e E g G and %%, with the flags
//! `- + space 0 #`, a width, a precision, and `*` for both. An integer
//! conversion keeps the low 64 bits, and `ll` keeps each digit. In Tcl
//! 9.1 an integer conversion with no size keeps the low 32 bits, `L` is
//! `ll`, and `j`, `q`, `z`, and `t` are `l` (TIP 697).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const expr = @import("expr.zig");
const bigint = @import("bigint.zig");
const stringcmd = @import("stringcmd.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;

const Spec = struct {
    left: bool = false,
    plus: bool = false,
    space: bool = false,
    zero: bool = false,
    alt: bool = false,
    width: usize = 0,
    prec: ?usize = null,
    long: bool = false,
    /// The size `ll`: an integer prints with all its digits.
    full: bool = false,
};

pub fn cmdFormat(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("format formatString ?arg ...?");
    const src: Args = .{ .it = it, .argv = argv[2..] };
    return .{ .str = try render(src, it.alloc(), try it.str(argv[1]), argv.len - 2) };
}

/// The arguments of the `format` command as a source of `render`.
const Args = struct {
    it: *Interp,
    argv: []const Value,

    pub fn str(s: Args, k: usize) Error![]const u8 {
        return s.it.str(s.argv[k]);
    }
    /// The words of argument `k` in a message of a bad number.
    pub fn gotText(s: Args, k: usize) Error![]const u8 {
        return s.it.gotText(s.argv[k]);
    }
    /// A width, a precision, or the code of `%c`: Tcl 8.6 reads them
    /// with `Tcl_GetIntFromObj`.
    pub fn int(s: Args, k: usize) Error!i64 {
        return s.it.int86(s.argv[k]);
    }
    pub fn intArg(s: Args, k: usize) Error!Value {
        return expr.intArg(s.it, s.argv[k]);
    }
    pub fn low64(s: Args, v: Value) Error!i64 {
        return bigint.low64(s.it, v);
    }
    /// True when an integer conversion with no size keeps 32 bits.
    pub fn narrow(s: Args) bool {
        return s.it.tcl9();
    }
    pub fn digits(s: Args, v: Value, base: u8, case: std.fmt.Case) Error![]const u8 {
        return bigint.digits(s.it, v, base, case);
    }
    pub fn number(s: Args, k: usize) Error!?Value {
        return s.argv[k].asNumber();
    }
    /// Charges `n` bytes of padding before they are written.
    pub fn work(s: Args, n: usize) Error!void {
        return stringcmd.chargeWork(s.it, n);
    }
    pub fn fail(s: Args, comptime fmt: []const u8, args: anytype) Error {
        return s.it.fail(fmt, args);
    }

    pub fn failCode(s: Args, code: []const u8, comptime fmt: []const u8, args: anytype) Error {
        return s.it.failCode(code, fmt, args);
    }
};

/// The text of the format string `f` with `n` arguments from `src`. The
/// source has the functions of `Args`: the text, the int, the integer
/// value, and the number of argument `k`, the low 64 bits and the digits
/// of an integer value, `narrow` for the sizes of Tcl 9.1, `work` for
/// the compute units, and `fail` for an error message. The C packages
/// of `src/cext` have their own source.
pub fn render(src: anytype, a: std.mem.Allocator, f: []const u8, n: usize) ![]const u8 {
    // The text of the format string and about 16 bytes for each argument:
    // one allocation for most results, in the place of a growth for each
    // part.
    var out: std.ArrayList(u8) = try .initCapacity(a, f.len + 16 * n);
    // The digits of one integer conversion: 64 binary digits at most.
    var digit_buf: [72]u8 = undefined;
    var next: usize = 0;
    var saw_pos = false;
    var saw_seq = false;
    var i: usize = 0;
    while (i < f.len) {
        if (f[i] != '%') {
            try out.append(a, f[i]);
            i += 1;
            continue;
        }
        i += 1;
        if (i >= f.len) {
            if (!saw_pos and next >= n) return src.fail("not enough arguments for all format specifiers", .{});
            return src.fail("format string ended in middle of field specifier", .{});
        }
        if (f[i] == '%') {
            try out.append(a, '%');
            i += 1;
            continue;
        }
        // The form %n$ names the argument.
        var positional: ?usize = null;
        var di = i;
        while (di < f.len and std.ascii.isDigit(f[di])) di += 1;
        if (di > i and di < f.len and f[di] == '$') {
            if (saw_seq) return src.fail("cannot mix \"%\" and \"%n$\" conversion specifiers", .{});
            saw_pos = true;
            const k = std.fmt.parseInt(usize, f[i..di], 10) catch std.math.maxInt(usize);
            if (k == 0 or k > n) return src.fail("\"%n$\" argument index out of range", .{});
            positional = k - 1;
            i = di + 1;
        } else {
            if (saw_pos) return src.fail("cannot mix \"%\" and \"%n$\" conversion specifiers", .{});
            saw_seq = true;
        }
        var sp: Spec = .{};
        var short = false;
        while (i < f.len) : (i += 1) {
            switch (f[i]) {
                '-' => sp.left = true,
                '+' => sp.plus = true,
                ' ' => sp.space = true,
                '0' => sp.zero = true,
                '#' => sp.alt = true,
                else => break,
            }
        }
        // With %n$, a `*` reads the argument n and the value follows it.
        var pos: ?usize = positional;
        if (i < f.len and f[i] == '*') {
            var w: i64 = 0;
            if (pos) |k| {
                w = try src.int(k);
                pos = k + 1;
            } else {
                if (next >= n) return src.fail("not enough arguments for all format specifiers", .{});
                w = try src.int(next);
                next += 1;
            }
            if (w < 0) sp.left = true;
            sp.width = @intCast(@min(@abs(w), 1 << 40));
            i += 1;
        } else while (i < f.len and std.ascii.isDigit(f[i])) : (i += 1) {
            sp.width = @min(sp.width * 10 + (f[i] - '0'), 1 << 40);
        }
        if (sp.width > max_size) return src.fail("max size for a Tcl value exceeded", .{});
        if (i < f.len and f[i] == '.') {
            i += 1;
            var p: usize = 0;
            if (i < f.len and f[i] == '*') {
                var w: i64 = 0;
                if (pos) |k| {
                    if (k >= n) return src.fail("\"%n$\" argument index out of range", .{});
                    w = try src.int(k);
                    pos = k + 1;
                } else {
                    if (next >= n) return src.fail("not enough arguments for all format specifiers", .{});
                    w = try src.int(next);
                    next += 1;
                }
                p = @intCast(std.math.clamp(w, 0, 1 << 40));
                i += 1;
            } else while (i < f.len and std.ascii.isDigit(f[i])) : (i += 1) {
                p = @min(p * 10 + (f[i] - '0'), 1 << 40);
            }
            sp.prec = p;
        }
        const nine = src.narrow();
        while (i < f.len) : (i += 1) switch (f[i]) {
            'l' => {
                if (sp.long) sp.full = true;
                sp.long = true;
            },
            // Tcl 8.6 has no size L.
            'L' => {
                if (!nine) break;
                sp.full = true;
                sp.long = true;
            },
            'h' => short = true,
            // A pointer of ztcl has 64 bits in `tcl_platform`, so `z`
            // and `t` are `l`.
            'j', 'q', 'z', 't' => {
                if (!nine) break;
                sp.long = true;
            },
            else => break,
        };
        if (i >= f.len) return src.fail("format string ended in middle of field specifier", .{});
        var conv = f[i];
        i += 1;
        // Tcl 9 has %p: a pointer, as %#x with the size of a pointer.
        if (conv == 'p' and nine) {
            conv = 'x';
            sp.alt = true;
            sp.long = true;
        }
        const narrow = nine and !sp.long;
        if (std.mem.indexOfScalar(u8, "diuxXobcsfeEgG", conv) == null) {
            return src.fail("bad field specifier \"{c}\"", .{conv});
        }
        var arg_at = next;
        if (positional != null) {
            arg_at = pos.?;
            if (arg_at >= n) return src.fail("\"%n$\" argument index out of range", .{});
        } else {
            if (next >= n) return src.fail("not enough arguments for all format specifiers", .{});
            next += 1;
        }
        var sign: []const u8 = "";
        var body: []const u8 = "";
        // The zeros of the precision before the body, or in a float after
        // its digits, and the exponent that follows them.
        var zeros: usize = 0;
        var tail: []const u8 = "";
        const kind: enum { text, int, float } = switch (conv) {
            's', 'c' => .text,
            'd', 'i', 'u', 'x', 'X', 'o', 'b' => .int,
            else => .float,
        };
        sw: switch (conv) {
            's' => {
                body = try src.str(arg_at);
                // The precision counts characters.
                if (sp.prec) |p| {
                    var end: usize = 0;
                    var count: usize = 0;
                    while (end < body.len and count < p) : (count += 1) {
                        end += std.unicode.utf8ByteSequenceLength(body[end]) catch 1;
                    }
                    body = body[0..@min(end, body.len)];
                }
            },
            'c' => {
                const cp = try src.int(arg_at);
                var b: [4]u8 = undefined;
                // A surrogate half has the three-byte form, as in Tcl.
                const c: u21 = if (cp < 0 or cp > 0x10ffff) 0xfffd else @intCast(cp);
                const nb = std.unicode.wtf8Encode(c, &b) catch unreachable;
                body = try a.dupe(u8, b[0..nb]);
            },
            'd', 'i' => {
                const iv = try src.intArg(arg_at);
                if (iv == .str and sp.full) {
                    const t = value.trimSpace(iv.str);
                    const neg = t[0] == '-';
                    sign = if (neg) (if (nine and sp.alt) "-0d" else "-") else if (sp.plus) (if (nine and sp.alt) "+0d" else "+") else if (sp.space) (if (nine and sp.alt) " 0d" else " ") else if (nine and sp.alt) "0d" else "";
                    body = if (neg) t[1..] else t;
                    break :sw;
                }
                var v = try src.low64(iv);
                if (short) v = @as(i16, @truncate(v)) else if (narrow) v = @as(i32, @truncate(v));
                // Tcl 9 gives the prefix 0d to a value that is not 0.
                const dp = nine and sp.alt and v != 0;
                sign = if (v < 0) (if (dp) "-0d" else "-") else if (sp.plus) (if (dp) "+0d" else "+") else if (sp.space) (if (dp) " 0d" else " ") else if (dp) "0d" else "";
                body = std.fmt.bufPrint(&digit_buf, "{d}", .{@abs(v)}) catch unreachable;
            },
            'u', 'x', 'X', 'o', 'b' => {
                const uv = try src.intArg(arg_at);
                // Tcl 8.6 refuses %llu for each value.
                if (sp.full and conv == 'u' and (!nine or (if (uv == .str) uv.str.len > 0 and value.trimSpace(uv.str)[0] == '-' else uv.int < 0))) return src.fail("unsigned bignum format is invalid", .{});
                if (sp.full and (uv == .str or uv.int < 0)) {
                    const base: u8 = switch (conv) {
                        'u' => 10,
                        'o' => 8,
                        'b' => 2,
                        else => 16,
                    };
                    const t = try src.digits(uv, base, if (conv == 'X') .upper else .lower);
                    const neg = t[0] == '-';
                    // The alternate form has its prefix after the sign.
                    // Tcl 9 gives 0o for octal and 0x for %X.
                    const pre: []const u8 = if (!sp.alt) "" else switch (conv) {
                        'x' => "0x",
                        'X' => if (nine) "0x" else "0X",
                        'o' => if (nine) "0o" else "0",
                        'b' => "0b",
                        else => "",
                    };
                    sign = if (neg) switch (pre.len) {
                        0 => "-",
                        1 => "-0",
                        else => switch (pre[1]) {
                            'x' => "-0x",
                            'X' => "-0X",
                            'o' => "-0o",
                            else => "-0b",
                        },
                    } else pre;
                    body = if (neg) t[1..] else t;
                    break :sw;
                }
                const v = try src.low64(uv);
                var u: u64 = @bitCast(v);
                if (short) u &= 0xffff else if (narrow) u &= 0xffffffff;
                body = switch (conv) {
                    'u' => std.fmt.bufPrint(&digit_buf, "{d}", .{u}),
                    'x' => std.fmt.bufPrint(&digit_buf, "{x}", .{u}),
                    'X' => std.fmt.bufPrint(&digit_buf, "{X}", .{u}),
                    'o' => std.fmt.bufPrint(&digit_buf, "{o}", .{u}),
                    else => std.fmt.bufPrint(&digit_buf, "{b}", .{u}),
                } catch unreachable;
                // Tcl 9 gives the prefix 0o for octal and 0x for %X, and
                // no prefix for the value 0.
                if (sp.alt) sign = switch (conv) {
                    'x' => if (nine and u == 0) "" else "0x",
                    'X' => if (nine) (if (u == 0) "" else "0x") else "0X",
                    'o' => if (u == 0) "" else if (nine) "0o" else "0",
                    'b' => if (nine and u == 0) "" else "0b",
                    else => "",
                };
            },
            else => {
                const nv = try src.number(arg_at) orelse
                    return src.failCode("TCL VALUE NUMBER", "expected floating-point number but got {s}", .{try src.gotText(arg_at)});
                var x: f64 = if (nv == .int) @floatFromInt(nv.int) else nv.double;
                const neg = std.math.signbit(x) and !std.math.isNan(x);
                sign = if (neg) "-" else if (sp.plus) "+" else if (sp.space) " " else "";
                x = @abs(x);
                const prec = sp.prec orelse 6;
                const kept = @min(prec, max_prec);
                body = (if (conv == 'f' and !sp.alt) fastFixed(&digit_buf, x, prec) else null) orelse try formatFloat(a, x, conv, kept, sp.alt);
                // The digits after `kept` are zeros, which %g drops.
                if (prec > kept and std.math.isFinite(x) and (sp.alt or conv | 0x20 != 'g')) {
                    zeros = prec - kept;
                    const e = std.mem.indexOfAny(u8, body, "eE") orelse body.len;
                    tail = body[e..];
                    body = body[0..e];
                }
                if (std.math.isNan(x) or std.math.isInf(x)) sp.zero = false;
            },
        }
        if (kind == .int and sp.prec != null) {
            // The precision of an integer is the least count of digits.
            zeros = sp.prec.? -| body.len;
            sp.zero = false;
        }
        // Tcl 9 lets the flag 0 win over `-` for an integer.
        if (nine and sp.zero and sp.left and kind == .int) sp.left = false;
        if (zeros > max_size) return src.fail("max size for a Tcl value exceeded", .{});
        // The width counts characters.
        var len = sign.len + zeros + tail.len;
        for (body) |ch| {
            if (ch & 0xC0 != 0x80) len += 1;
        }
        const pad = sp.width -| len;
        // The digits of a float come before its zeros, and the digits of
        // an integer after them.
        try src.work(pad + zeros);
        try out.ensureUnusedCapacity(a, pad + sign.len + zeros + body.len + tail.len);
        if (!sp.left and !sp.zero) out.appendNTimesAssumeCapacity(' ', pad);
        out.appendSliceAssumeCapacity(sign);
        if (!sp.left and sp.zero) out.appendNTimesAssumeCapacity('0', pad);
        if (kind == .float) out.appendSliceAssumeCapacity(body);
        out.appendNTimesAssumeCapacity('0', zeros);
        if (kind != .float) out.appendSliceAssumeCapacity(body);
        out.appendSliceAssumeCapacity(tail);
        if (sp.left) out.appendNTimesAssumeCapacity(' ', pad);
    }
    return out.items;
}

/// The most characters of a width, and the most zeros of a precision.
const max_size = 1 << 28;

/// No digit after this count of decimals or of significant digits is
/// other than 0: the last bit of a double is 2^-1074.
const max_prec = 1100;

const pow10 = [_]f64{ 1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };
const pow10_int = [_]u64{ 1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };

/// %f of a double `x` that is not negative and finite, with `prec`
/// decimals, in `buf`, with no allocation, or null when `rounded` must
/// do it. The value times 10^prec in a double is within half a unit in
/// the last place of the exact product (10^prec is exact), so its
/// rounding to an integer is the rounding of the exact value unless the
/// fraction is near one half: there, and for a product of 2^53 or more,
/// `rounded` decides (with the ties to even).
pub fn fastFixed(buf: []u8, x: f64, prec: usize) ?[]const u8 {
    if (prec >= pow10.len or !(x < 1e15)) return null;
    const y = x * pow10[prec];
    if (!(y < 9.0e15)) return null;
    const fl = @floor(y);
    const fr = y - fl;
    if (@abs(fr - 0.5) <= @max(y, 1.0) * 1e-15) return null;
    const n: u64 = @as(u64, @intFromFloat(fl)) + @intFromBool(fr > 0.5);
    const scale = pow10_int[prec];
    const whole = n / scale;
    const frac = n % scale;
    if (prec == 0) return std.fmt.bufPrint(buf, "{d}", .{whole}) catch null;
    return std.fmt.bufPrint(buf, "{d}.{d:0>[2]}", .{ whole, frac, prec }) catch null;
}

/// The significant digits of a double, with no zeros at the end, and
/// the decimal exponent of the first one. Zero has no digits.
const Decimal = struct {
    d: []u8,
    exp: i32 = 0,

    fn of(d: []u8, exp: i32) Decimal {
        return .{ .d = d[0..std.mem.trimEnd(u8, d, "0").len], .exp = exp };
    }

    /// The count of digits up to `n` digits, or with `point` up to `n`
    /// digits after the decimal point.
    fn keep(x: Decimal, n: usize, point: bool) i64 {
        return @as(i64, @intCast(n)) + if (point) @as(i64, x.exp) + 1 else 0;
    }

    /// The first `count` digits, with the rest rounded half to even.
    fn cut(x: Decimal, count: i64) Decimal {
        if (count >= x.d.len) return x;
        if (count < 0) return .{ .d = x.d[0..0] };
        const k: usize = @intCast(count);
        const odd = k > 0 and x.d[k - 1] % 2 == 1;
        if (x.d[k] < '5' or (x.d[k] == '5' and k + 1 == x.d.len and !odd)) return of(x.d[0..k], x.exp);
        var i = k;
        while (i > 0) {
            i -= 1;
            if (x.d[i] == '9') continue;
            x.d[i] += 1;
            return .{ .d = x.d[0 .. i + 1], .exp = x.exp };
        }
        x.d[0] = '1';
        return .{ .d = x.d[0..1], .exp = x.exp + 1 };
    }
};

/// A double has at most this count of significant digits.
const max_digits = 767;

/// The digits of `x`, which is finite and not negative, rounded to `n`
/// digits, or with `point` to `n` digits after the decimal point.
///
/// The shortest digits that read back to `x` give the result of the
/// exact value when at most 15 digits stay, because each decimal of 15
/// digits reads back from its double. There are two exceptions. The
/// shortest digits can be a 5 one place after the last kept digit, where
/// the exact value is above, below, or at the half. The digits of a
/// subnormal double can be as few as one (`5e-324`, #1606). These cases
/// use all the digits of the exact value.
fn rounded(buf: *[max_digits]u8, x: f64, n: usize, point: bool) Decimal {
    if (x == 0) return .{ .d = buf[0..0] };
    if (x >= std.math.floatMin(f64)) {
        const float = std.fmt.float;
        const tables = if (@import("builtin").mode == .small) &float.Backend64_TablesSmall else &float.Backend64_TablesFull;
        const s = float.binaryToDecimal(u64, @bitCast(x), 52, 11, false, tables);
        const len = std.fmt.printInt(buf, s.mantissa, 10, .lower, .{});
        const short: Decimal = .of(buf[0..len], s.exponent + @as(i32, @intCast(len)) - 1);
        const kept = short.keep(n, point);
        if (kept <= 15 and !(kept + 1 == short.d.len and short.d[short.d.len - 1] == '5')) return short.cut(kept);
    }
    const all: Decimal = .of(buf, value.exactDigits(x, buf.len, buf));
    return all.cut(all.keep(n, point));
}

/// Formats a double that is not negative as %f, %e, or %g does.
pub fn formatFloat(a: std.mem.Allocator, x: f64, conv: u8, prec_in: usize, alt: bool) std.mem.Allocator.Error![]const u8 {
    const upper = conv == 'E' or conv == 'G';
    if (std.math.isNan(x)) return if (upper) "NAN" else "nan";
    if (std.math.isInf(x)) return if (upper) "INF" else "inf";
    var prec = prec_in;
    var buf: [max_digits]u8 = undefined;
    switch (conv) {
        'f' => return fixed(a, rounded(&buf, x, prec, true), prec, alt),
        'e', 'E' => return sci(a, rounded(&buf, x, prec + 1, false), prec, alt, upper),
        else => {
            prec = @max(prec, 1);
            const v = rounded(&buf, x, prec, false);
            // %g drops the zeros at the end of the fraction.
            const count = if (alt) prec else @max(v.d.len, 1);
            if (v.exp < -4 or v.exp >= prec) return sci(a, v, count - 1, alt, upper);
            return fixed(a, v, @intCast(@max(@as(i64, @intCast(count)) - 1 - v.exp, 0)), alt);
        },
    }
}

/// Fixed form with `prec` decimals. With `alt` it always has a point.
fn fixed(a: std.mem.Allocator, v: Decimal, prec: usize, alt: bool) std.mem.Allocator.Error![]const u8 {
    const whole: usize = @intCast(@max(v.exp, 0) + 1);
    const dot = alt or prec > 0;
    const out = try a.alloc(u8, whole + @intFromBool(dot) + prec);
    @memset(out, '0');
    if (dot) out[whole] = '.';
    for (v.d, 0..) |c, k| {
        const at = @as(i64, @intCast(whole + k)) - 1 - v.exp;
        out[@intCast(if (at < whole) at else at + 1)] = c;
    }
    return out;
}

/// Scientific form with `prec` decimals, a sign, and two digits or more
/// in the exponent.
fn sci(a: std.mem.Allocator, v: Decimal, prec: usize, alt: bool, upper: bool) std.mem.Allocator.Error![]const u8 {
    const dot: usize = @intFromBool(alt or prec > 0);
    const end = 1 + dot + prec;
    const out = try a.alloc(u8, end + 5);
    @memset(out[0..end], '0');
    if (dot > 0) out[1] = '.';
    if (v.d.len > 0) {
        out[0] = v.d[0];
        @memcpy(out[1 + dot ..][0 .. v.d.len - 1], v.d[1..]);
    }
    const e = std.fmt.bufPrint(out[end..], "{c}{c}{d:0>2}", .{
        @as(u8, if (upper) 'E' else 'e'),
        @as(u8, if (v.exp < 0) '-' else '+'),
        @abs(v.exp),
    }) catch unreachable;
    return out[0 .. end + e.len];
}
