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
/// of an integer value, `narrow` for the sizes of Tcl 9.1, and `fail`
/// for an error message. The C packages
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
        if (sp.width > 1 << 28) return src.fail("max size for a Tcl value exceeded", .{});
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
                p = @intCast(std.math.clamp(w, 0, 1 << 20));
                i += 1;
            } else while (i < f.len and std.ascii.isDigit(f[i])) : (i += 1) {
                p = @min(p * 10 + (f[i] - '0'), 1 << 20);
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
        var numeric = true;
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
                numeric = false;
            },
            'c' => {
                const cp = try src.int(arg_at);
                var b: [4]u8 = undefined;
                // A surrogate half has the three-byte form, as in Tcl.
                const c: u21 = if (cp < 0 or cp > 0x10ffff) 0xfffd else @intCast(cp);
                const nb = std.unicode.wtf8Encode(c, &b) catch unreachable;
                body = try a.dupe(u8, b[0..nb]);
                numeric = false;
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
                body = if (conv == 'f' and !sp.alt) fastFixed(&digit_buf, x, sp.prec orelse 6) orelse try formatFloat(a, x, conv, sp.prec, sp.alt) else try formatFloat(a, x, conv, sp.prec, sp.alt);
                if (sp.alt and std.math.isFinite(x) and std.mem.indexOfScalar(u8, body, '.') == null) {
                    // The alternate form always has a decimal point.
                    const e = std.mem.indexOfAny(u8, body, "eE") orelse body.len;
                    body = try std.mem.concat(a, u8, &.{ body[0..e], ".", body[e..] });
                }
                if (std.math.isNan(x) or std.math.isInf(x)) sp.zero = false;
            },
        }
        if (numeric and sp.prec != null and std.mem.indexOfScalar(u8, "diuxXob", conv) != null) {
            // The precision of an integer is the least count of digits.
            if (body.len < sp.prec.?) {
                const z = try a.alloc(u8, sp.prec.? - body.len);
                @memset(z, '0');
                body = try std.mem.concat(a, u8, &.{ z, body });
            }
            sp.zero = false;
        }
        // Tcl 9 lets the flag 0 win over `-` for an integer.
        if (nine and sp.zero and sp.left and std.mem.indexOfScalar(u8, "diuxXob", conv) != null) sp.left = false;
        // The width counts characters.
        var len = sign.len;
        for (body) |ch| {
            if (ch & 0xC0 != 0x80) len += 1;
        }
        const pad = if (sp.width > len) sp.width - len else 0;
        if (sp.left) {
            try out.appendSlice(a, sign);
            try out.appendSlice(a, body);
            try out.appendNTimes(a, ' ', pad);
        } else if (sp.zero) {
            try out.appendSlice(a, sign);
            try out.appendNTimes(a, '0', pad);
            try out.appendSlice(a, body);
        } else {
            try out.appendNTimes(a, ' ', pad);
            try out.appendSlice(a, sign);
            try out.appendSlice(a, body);
        }
    }
    return out.items;
}

const pow10 = [_]f64{ 1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };
const pow10_int = [_]u64{ 1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };

/// %f of a double `x` that is not negative and finite, with `prec`
/// decimals, in `buf`, with no allocation, or null when `fixed` must
/// do it. The value times 10^prec in a double is within half a unit in
/// the last place of the exact product (10^prec is exact), so its
/// rounding to an integer is the rounding of the exact value unless the
/// fraction is near one half: there, and for a product of 2^53 or more,
/// the exact path decides (with the ties to even of `fixed`).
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

/// Formats a double that is not negative as %f, %e, or %g does.
pub fn formatFloat(a: std.mem.Allocator, x: f64, conv: u8, prec_in: ?usize, alt: bool) std.mem.Allocator.Error![]const u8 {
    const upper = conv == 'E' or conv == 'G';
    if (std.math.isNan(x)) return if (upper) "NAN" else "nan";
    if (std.math.isInf(x)) return if (upper) "INF" else "inf";
    var prec: usize = @min(prec_in orelse 6, 300);
    const buf = try a.alloc(u8, 400 + prec);
    switch (conv) {
        'f' => return fixed(a, buf, x, prec),
        'e', 'E' => return sci(a, buf, x, prec, upper),
        else => {
            if (prec == 0) prec = 1;
            if (x != 0 and (prec > short_digits or isSubnormal(x))) {
                const exp = value.exactDigits(x, prec, buf);
                const body = if (exp < -4 or exp >= prec)
                    try sciExact(a, x, prec - 1, upper)
                else
                    try fixedExact(a, x, @intCast(@as(i64, @intCast(prec)) - 1 - exp));
                if (alt) return body;
                return trimFraction(a, body);
            }
            // The exponent after the value is rounded to `prec` digits.
            const s = std.fmt.float.render(buf, x, .{ .mode = .scientific, .precision = prec - 1 }) catch return error.OutOfMemory;
            const epos = std.mem.indexOfScalar(u8, s, 'e').?;
            const exp = std.fmt.parseInt(i32, s[epos + 1 ..], 10) catch 0;
            var body: []const u8 = undefined;
            if (x != 0 and (exp < -4 or exp >= prec)) {
                body = try sci(a, try a.alloc(u8, 400 + prec), x, prec - 1, upper);
            } else {
                const decimals: usize = @intCast(@as(i64, @intCast(prec)) - 1 - exp);
                body = std.fmt.float.render(buf, x, .{ .mode = .decimal, .precision = decimals }) catch return error.OutOfMemory;
            }
            if (alt) return body;
            return trimFraction(a, body);
        },
    }
}

/// %g drops the zeros at the end of the fraction.
fn trimFraction(a: std.mem.Allocator, body: []const u8) std.mem.Allocator.Error![]const u8 {
    const e2 = std.mem.indexOfAny(u8, body, "eE") orelse body.len;
    var m = body[0..e2];
    if (std.mem.indexOfScalar(u8, m, '.') != null) {
        m = std.mem.trimEnd(u8, m, "0");
        m = std.mem.trimEnd(u8, m, ".");
    }
    return std.mem.concat(a, u8, &.{ m, body[e2..] });
}

/// A conversion with more significant digits than this uses the exact
/// decimal value of the double (`value.exactDigits`), as Tcl does. The
/// other conversions round the shortest digits that read back.
const short_digits = 15;

/// True for a positive subnormal double. Its shortest digits can be as
/// few as one (`5e-324`), so a conversion pads them with zeros where the
/// exact value has other digits (#1606). These conversions use the exact
/// decimal value.
fn isSubnormal(x: f64) bool {
    return x < std.math.floatMin(f64);
}

/// True when %f of the positive double `x` with `prec` decimals has more
/// than `short_digits` significant digits. The estimate of the exponent
/// can be one too high, so a few shorter conversions use the exact path.
fn fixedIsLong(x: f64, prec: usize) bool {
    const exp: i64 = @intFromFloat(@floor(@log10(x)));
    return exp + 2 + @as(i64, @intCast(prec)) > short_digits;
}

/// Scientific form of the positive double `x` with `prec` decimals,
/// from the exact decimal value of `x`.
fn sciExact(a: std.mem.Allocator, x: f64, prec: usize, upper: bool) std.mem.Allocator.Error![]const u8 {
    const digs = try a.alloc(u8, prec + 1);
    const exp = value.exactDigits(x, prec + 1, digs);
    return std.fmt.allocPrint(a, "{s}{s}{s}{c}{c}{d:0>2}", .{
        digs[0..1],
        if (prec > 0) "." else "",
        digs[1..],
        @as(u8, if (upper) 'E' else 'e'),
        @as(u8, if (exp < 0) '-' else '+'),
        @abs(exp),
    });
}

/// Fixed form of the positive double `x` with `prec` decimals, from the
/// exact decimal value of `x`, rounded half to even.
fn fixedExact(a: std.mem.Allocator, x: f64, prec: usize) std.mem.Allocator.Error![]const u8 {
    // All the digits of `x`: a double has at most 767.
    var all: [800]u8 = undefined;
    const first = value.exactDigits(x, all.len, &all);
    // The count of the digits from the first one to the last decimal.
    const count: i64 = @as(i64, first) + 1 + @as(i64, @intCast(prec));
    var digs: []const u8 = "";
    var exp: i64 = first;
    if (count >= 1) {
        const d = try a.alloc(u8, @intCast(count));
        exp = value.exactDigits(x, d.len, d);
        digs = d;
    } else if (count == 0) {
        // The first digit is one place after the last decimal.
        const rest = std.mem.trimEnd(u8, all[1..], "0");
        if (all[0] > '5' or (all[0] == '5' and rest.len > 0)) {
            digs = "1";
            exp = first + 1;
        }
    }
    var out: std.ArrayList(u8) = .empty;
    var w: i64 = @max(exp, 0);
    const last: i64 = -@as(i64, @intCast(prec));
    while (w >= last) : (w -= 1) {
        const k = exp - w;
        try out.append(a, if (k >= 0 and k < digs.len) digs[@intCast(k)] else '0');
        if (w == 0 and prec > 0) try out.append(a, '.');
    }
    return out.items;
}

/// The order of the exact value of the positive double `x` and the
/// value of the decimal text `dec` (an optional `-`, digits, and an
/// optional `.`), with no sign. `value.exactDigits` with more digits
/// than a double has gives all the digits of `x` with no rounding.
fn orderExact(x: f64, dec: []const u8) std.math.Order {
    var digs: [800]u8 = undefined;
    const xe = value.exactDigits(x, digs.len, &digs);
    const text = std.mem.trimStart(u8, dec, "-");
    const int_len: i32 = @intCast(std.mem.indexOfScalar(u8, text, '.') orelse text.len);
    // The significant digits of `dec` and the exponent of the first one.
    var sd: [64]u8 = undefined;
    var sn: usize = 0;
    var de: i32 = 0;
    var pos: i32 = 0;
    for (text) |c| {
        if (c == '.') continue;
        if (sn == 0 and c == '0') {
            pos += 1;
            continue;
        }
        if (sn == 0) de = int_len - 1 - pos;
        if (sn == sd.len) break;
        sd[sn] = c;
        sn += 1;
        pos += 1;
    }
    if (sn == 0) return .gt;
    if (xe != de) return std.math.order(xe, de);
    for (digs, 0..) |c, k| {
        const d = if (k < sn) sd[k] else '0';
        if (c != d) return std.math.order(c, d);
    }
    return .eq;
}

/// Fixed form with `prec` decimals, rounded as C does: by the exact
/// value of the double, and to the even digit at an exact half.
fn fixed(a: std.mem.Allocator, buf: []u8, x: f64, prec: usize) std.mem.Allocator.Error![]const u8 {
    if (x != 0 and (fixedIsLong(x, prec) or isSubnormal(x))) return fixedExact(a, x, prec);
    // The shortest digits that read back to `x`.
    const short = std.fmt.float.render(buf, x, .{ .mode = .decimal }) catch return error.OutOfMemory;
    const dot = std.mem.indexOfScalar(u8, short, '.');
    const decimals = if (dot) |d| short.len - d - 1 else 0;
    // Only digits that end in a 5 one place after the last kept place
    // can round the wrong way: the exact value can be below the half.
    if (decimals != prec + 1 or short[short.len - 1] != '5') {
        return std.fmt.float.render(try a.alloc(u8, buf.len), x, .{ .mode = .decimal, .precision = prec }) catch return error.OutOfMemory;
    }
    const order = orderExact(@abs(x), short);
    var keep = short[0 .. short.len - 1];
    if (prec == 0) keep = keep[0 .. keep.len - 1];
    const last = keep[keep.len - 1];
    const up = if (order == .eq) (last - '0') % 2 == 1 else order == .gt;
    const out = try a.alloc(u8, keep.len + 1);
    out[0] = '0';
    @memcpy(out[1..], keep);
    if (up) {
        // Add one to the last digit, with the carry.
        var i = out.len;
        while (i > 0) {
            i -= 1;
            if (out[i] == '.') continue;
            if (out[i] == '9') {
                out[i] = '0';
            } else {
                out[i] += 1;
                break;
            }
        }
    }
    return if (out[0] == '0') out[1..] else out;
}

/// Scientific form with a sign and two digits in the exponent.
fn sci(a: std.mem.Allocator, buf: []u8, x: f64, prec: usize, upper: bool) std.mem.Allocator.Error![]const u8 {
    if (x != 0 and (prec >= short_digits or isSubnormal(x))) return sciExact(a, x, prec, upper);
    const s = std.fmt.float.render(buf, x, .{ .mode = .scientific, .precision = prec }) catch return error.OutOfMemory;
    const epos = std.mem.indexOfScalar(u8, s, 'e').?;
    const exp = std.fmt.parseInt(i32, s[epos + 1 ..], 10) catch 0;
    return std.fmt.allocPrint(a, "{s}{c}{c}{d:0>2}", .{
        s[0..epos],
        @as(u8, if (upper) 'E' else 'e'),
        @as(u8, if (exp < 0) '-' else '+'),
        @abs(exp),
    });
}
