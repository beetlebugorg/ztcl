//! The `format` command: the conversions of C `printf` that Tcl has.
//!
//! Conversions: d i u x X o b c s f e E g G and %%, and in Tcl 9.1 a, A,
//! and p, with the flags `- + space 0 #`, a width, a precision, and `*`
//! for both. An integer conversion keeps the low 64 bits, and `ll` keeps
//! each digit. In Tcl 9.1 an integer conversion with no size keeps the low
//! 32 bits, `L` is `ll`, and `j`, `q`, `z`, `t`, and `I64` are `l`
//! (TIP 697).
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

    pub const Fail = Error;

    pub fn str(s: Args, k: usize) Error![]const u8 {
        return s.it.str(s.argv[k]);
    }
    /// The words of argument `k` in a message of a bad number.
    pub fn gotText(s: Args, k: usize) Error![]const u8 {
        return s.it.gotText(s.argv[k]);
    }
    /// As `gotText`, with the 50-byte cut of a message of a number parser.
    pub fn gotTextNumber(s: Args, k: usize) Error![]const u8 {
        return s.it.gotTextNumber(s.argv[k]);
    }
    /// A width or a precision: an int of C in Tcl 8.6, and 64 bits in
    /// Tcl 9.1.
    pub fn int(s: Args, k: usize) Error!i64 {
        return s.it.int86(s.argv[k]);
    }
    /// The code of `%c`.
    pub fn char(s: Args, k: usize) Error!i64 {
        return try s.it.cInt(s.argv[k]);
    }
    /// An `int`, or the text of a big integer.
    pub fn intArg(s: Args, k: usize) Error!Value {
        const n = try expr.intArg(s.it, s.argv[k]);
        return if (n == .big) .{ .str = try s.it.str(n) } else n;
    }
    pub fn low64(s: Args, v: Value) Error!i64 {
        return bigint.low64(s.it, v);
    }
    /// True for the sizes, the conversions, and the prefixes of Tcl 9.
    pub fn nine(s: Args) bool {
        return s.it.tcl9();
    }
    /// True when an integer conversion with no size keeps 32 bits.
    pub fn narrow(s: Args) bool {
        return s.it.tcl9();
    }
    pub fn digits(s: Args, v: Value, base: u8, case: std.fmt.Case) Error![]const u8 {
        return bigint.digits(s.it, v, base, case);
    }
    pub fn number(s: Args, k: usize) Error!?Value {
        const v = s.argv[k];
        if (v == .double or v == .int) return v;
        const n = try expr.numberOf(s.it, v) orelse return null;
        // An integer of more than 64 bits is decimal text here.
        return n.asNumber();
    }
    /// Charges `n` bytes of padding before they are written.
    pub fn work(s: Args, n: usize) Error!void {
        if (n >= stringcmd.bytes_per_unit) try stringcmd.chargeWork(s.it, n);
    }
    pub fn failCode(s: Args, code: []const u8, comptime fmt: []const u8, args: anytype) Error {
        return s.it.failCode(code, fmt, args);
    }
};

/// The text of the format string `f` with `n` arguments from `src`. The
/// source has the functions of `Args`: the text, the int, the code of a
/// character, the integer value, and the number of argument `k`, the low
/// 64 bits and the digits of an integer value, `nine` for the syntax of
/// Tcl 9, `narrow` for the int of Tcl 9.1, `work` for the compute units, and `failCode` for an error
/// message. The C packages of `src/cext` have their own source.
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
        if (i < f.len and f[i] == '%') {
            try out.append(a, '%');
            i += 1;
            continue;
        }
        // The form %n$ names the argument.
        var positional: ?usize = null;
        var di = i;
        while (di < f.len and std.ascii.isDigit(f[di])) di += 1;
        if (di > i and di < f.len and f[di] == '$') {
            if (saw_seq) return mixed(src);
            saw_pos = true;
            const k = std.fmt.parseInt(usize, f[i..di], 10) catch std.math.maxInt(usize);
            // The position 0 becomes an index past each argument.
            positional = k -% 1;
            i = di + 1;
        } else {
            if (saw_pos) return mixed(src);
            saw_seq = true;
        }
        // The argument of the specifier. A `*` reads it, and the next
        // argument takes its place.
        var arg_at = positional orelse next;
        if (arg_at >= n) return noArgument(src, saw_pos);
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
        if (i < f.len and f[i] == '*') {
            if (arg_at + 1 >= n) return noArgument(src, saw_pos);
            const w = try src.int(arg_at);
            arg_at += 1;
            if (w < 0) sp.left = true;
            sp.width = @intCast(@min(@abs(w), max_count));
            i += 1;
            // Tcl reads digits after the `*` and does not use them.
            while (i < f.len and std.ascii.isDigit(f[i])) i += 1;
        } else sp.width = countAt(f, &i);
        if (sp.width > max_size) return src.failCode("TCL FORMAT OVERFLOW", "max size for a Tcl value exceeded", .{});
        if (i < f.len and f[i] == '.') {
            i += 1;
            if (i < f.len and f[i] == '*') {
                if (arg_at + 1 >= n) return noArgument(src, saw_pos);
                const w = try src.int(arg_at);
                arg_at += 1;
                sp.prec = @intCast(std.math.clamp(w, 0, max_count));
                i += 1;
            } else sp.prec = countAt(f, &i);
        }
        const nine = src.nine();
        // One size at most: a second one is a bad conversion.
        if (i < f.len) switch (f[i]) {
            'h' => {
                short = true;
                i += 1;
            },
            'l' => {
                sp.long = true;
                i += 1;
                if (i < f.len and f[i] == 'l') {
                    sp.full = true;
                    i += 1;
                }
            },
            // Tcl 8.6 has no other size. A pointer of ztcl has 64 bits in
            // `tcl_platform`, so `z` and `t` are `l`.
            'L', 'j', 'q', 'z', 't' => if (nine) {
                sp.long = true;
                sp.full = f[i] == 'L';
                i += 1;
            },
            // I and I32 are the size of a C int, and I64 is `l`.
            'I' => if (nine) {
                i += 1;
                sp.long = std.mem.startsWith(u8, f[i..], "64");
                if (sp.long or std.mem.startsWith(u8, f[i..], "32")) i += 2;
            },
            else => {},
        };
        if (!saw_pos) next = arg_at + 1;
        if (i >= f.len) return src.failCode("TCL FORMAT INCOMPLETE", "format string ended in middle of field specifier", .{});
        var conv = f[i];
        i += 1;
        // Tcl 9 has %p: a pointer, as %#x with the size of a pointer.
        const pointer = conv == 'p' and nine;
        if (pointer) {
            conv = 'x';
            sp.alt = true;
            sp.long = true;
            sp.full = false;
            short = false;
        }
        const narrow = src.narrow() and !sp.long;
        if (std.mem.indexOfScalar(u8, "diuxXobcsfeEgG", conv) == null and !(nine and conv | 0x20 == 'a')) {
            const len = std.unicode.utf8ByteSequenceLength(conv) catch 1;
            return src.failCode("TCL FORMAT BADTYPE", "bad field specifier \"{s}\"", .{f[i - 1 .. @min(i - 1 + len, f.len)]});
        }
        var sign: []const u8 = "";
        var prefix: []const u8 = "";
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
        switch (conv) {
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
                const cp = try src.char(arg_at);
                var b: [4]u8 = undefined;
                // A surrogate half has the three-byte form, as in Tcl.
                const c: u21 = if (cp < 0 or cp > 0x10ffff) 0xfffd else @intCast(cp);
                const nb = std.unicode.wtf8Encode(c, &b) catch unreachable;
                body = try a.dupe(u8, b[0..nb]);
            },
            'd', 'i', 'u', 'x', 'X', 'o', 'b' => {
                const signed = conv == 'd' or conv == 'i';
                // Tcl 8.6 refuses %llu for each value.
                if (sp.full and conv == 'u' and !nine) return badUnsigned(src);
                const v = try src.intArg(arg_at);
                // An integer of more than 64 bits is text.
                var neg = if (v == .str) value.trimSpace(v.str)[0] == '-' else v.int < 0;
                if (sp.full and conv == 'u' and neg) return badUnsigned(src);
                const base: u8 = switch (conv) {
                    'd', 'i', 'u' => 10,
                    'o' => 8,
                    'b' => 2,
                    else => 16,
                };
                const case: std.fmt.Case = if (conv == 'X') .upper else .lower;
                if (sp.full and v == .str) {
                    body = std.mem.trimStart(u8, if (base == 10) value.trimSpace(v.str) else try src.digits(v, base, case), "-");
                } else {
                    const low = try src.low64(v);
                    const bits: u16 = if (sp.full or !(short or narrow)) 64 else if (short) 16 else 32;
                    // The magnitude, or the bits of an unsigned conversion.
                    const u: u64 = if (sp.full) @abs(low) else if (signed) blk: {
                        const kept = low << @intCast(64 - bits) >> @intCast(64 - bits);
                        neg = kept < 0;
                        break :blk @abs(kept);
                    } else @as(u64, @bitCast(low)) & (@as(u64, std.math.maxInt(u64)) >> @intCast(64 - bits));
                    if (base == 10) {
                        body = digit_buf[0..std.fmt.printInt(&digit_buf, u, 10, .lower, .{})];
                    } else {
                        const shift: u6 = @ctz(base);
                        var rest = u;
                        var at = digit_buf.len;
                        while (true) {
                            at -= 1;
                            digit_buf[at] = std.fmt.digitToChar(@intCast(rest & (base - 1)), case);
                            rest >>= shift;
                            if (rest == 0) break;
                        }
                        body = digit_buf[at..];
                    }
                }
                // An unsigned conversion has a sign only with `ll`.
                if (signed or sp.full) sign = if (neg) "-" else if (sp.plus) "+" else if (sp.space) " " else "";
                const zero = body[0] == '0';
                // Tcl 9 gives 0d for decimal, 0o for octal, and 0x for
                // %X, and no prefix for the value 0 of a conversion
                // other than %p.
                if (sp.alt and (pointer or !zero or !(nine or conv == 'o'))) prefix = switch (conv) {
                    'x' => "0x",
                    'X' => if (nine) "0x" else "0X",
                    'o' => if (nine) "0o" else "0",
                    'b' => "0b",
                    else => if (nine and (signed or sp.full)) "0d" else "",
                };
            },
            else => {
                const nv = try src.number(arg_at) orelse
                    return src.failCode("TCL VALUE NUMBER", "expected floating-point number but got {s}", .{try src.gotTextNumber(arg_at)});
                var x: f64 = if (nv == .int) @floatFromInt(nv.int) else nv.double;
                if (std.math.isNan(x)) return src.failCode("TCL VALUE DOUBLE NAN", "floating point value is Not a Number", .{});
                sign = if (std.math.signbit(x)) "-" else if (sp.plus) "+" else if (sp.space) " " else "";
                x = @abs(x);
                const prec = sp.prec orelse 6;
                const kept = @min(prec, max_prec);
                if (conv | 0x20 == 'a' and std.math.isFinite(x)) {
                    prefix = "0x";
                    body = try hex(a, x, if (sp.prec == null) null else kept, sp.alt, conv == 'A');
                } else body = (if (conv == 'f' and !sp.alt) fastFixed(&digit_buf, x, prec) else null) orelse try formatFloat(a, x, conv, kept, sp.alt);
                // The digits after `kept` are zeros, which %g drops.
                if (prec > kept and std.math.isFinite(x) and (sp.alt or conv | 0x20 != 'g')) {
                    zeros = prec - kept;
                    const e = std.mem.indexOfAny(u8, body, if (prefix.len > 0) "p" else "eE") orelse body.len;
                    tail = body[e..];
                    body = body[0..e];
                }
                if (std.math.isInf(x)) sp.zero = false;
            },
        }
        if (kind == .int and sp.prec != null) {
            // The precision of an integer is the least count of digits.
            // The 0 of %#o in Tcl 8.6 is one of them.
            zeros = sp.prec.? -| body.len;
            if (zeros > 0 and std.mem.eql(u8, prefix, "0")) prefix = "";
            sp.zero = false;
        }
        // The flag 0 wins over `-` for an integer. A text with both has
        // its zeros on the right, and a float has blanks.
        if (sp.zero and sp.left and kind == .int) sp.left = false;
        if (zeros > max_size) return src.failCode("TCL FORMAT OVERFLOW", "max size for a Tcl value exceeded", .{});
        // The width counts characters.
        var len = sign.len + prefix.len + zeros + tail.len;
        for (body) |ch| {
            if (ch & 0xC0 != 0x80) len += 1;
        }
        const pad = sp.width -| len;
        // The digits of a float come before its zeros, and the digits of
        // an integer after them.
        try src.work(pad + zeros);
        try out.ensureUnusedCapacity(a, pad + sign.len + prefix.len + zeros + body.len + tail.len);
        if (pad + zeros == 0) {
            // Most fields have no padding, and an append of no bytes has
            // the cost of a call.
            for (sign) |ch| out.appendAssumeCapacity(ch);
            for (prefix) |ch| out.appendAssumeCapacity(ch);
            out.appendSliceAssumeCapacity(body);
            continue;
        }
        if (pad > 0 and !sp.left and !sp.zero) out.appendNTimesAssumeCapacity(' ', pad);
        for (sign) |ch| out.appendAssumeCapacity(ch);
        for (prefix) |ch| out.appendAssumeCapacity(ch);
        if (pad > 0 and !sp.left and sp.zero) out.appendNTimesAssumeCapacity('0', pad);
        if (kind == .float) out.appendSliceAssumeCapacity(body);
        if (zeros > 0) out.appendNTimesAssumeCapacity('0', zeros);
        if (kind != .float) out.appendSliceAssumeCapacity(body);
        for (tail) |ch| out.appendAssumeCapacity(ch);
        if (pad > 0 and sp.left) out.appendNTimesAssumeCapacity(if (sp.zero and kind == .text) '0' else ' ', pad);
    }
    return out.items;
}

/// The error of a specifier with no argument: of `%n$`, or of the next one.
fn noArgument(src: anytype, positional: bool) @TypeOf(src).Fail {
    if (positional) return src.failCode("TCL FORMAT INDEXRANGE", "\"%n$\" argument index out of range", .{});
    return src.failCode("TCL FORMAT FIELDVARMISMATCH", "not enough arguments for all format specifiers", .{});
}

fn mixed(src: anytype) @TypeOf(src).Fail {
    return src.failCode("TCL FORMAT MIXEDSPECTYPES", "cannot mix \"%\" and \"%n$\" conversion specifiers", .{});
}

fn badUnsigned(src: anytype) @TypeOf(src).Fail {
    return src.failCode("TCL FORMAT BADUNSIGNED", "unsigned bignum format is invalid", .{});
}

/// The most characters of a width, and the most zeros of a precision.
const max_size = 1 << 28;

/// A larger width or precision is this one. It is above `max_size` with
/// room for the digits of a value, and it fits a `usize` of 32 bits.
const max_count = 1 << 30;

/// The digits of a width or a precision at `i.*`, at most `max_count`.
fn countAt(f: []const u8, i: *usize) usize {
    var n: u64 = 0;
    while (i.* < f.len and std.ascii.isDigit(f[i.*])) : (i.* += 1) n = @min(n * 10 + (f[i.*] - '0'), max_count);
    return @intCast(n);
}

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

/// Formats a double that is not negative and no NaN as %f, %e, or %g does.
pub fn formatFloat(a: std.mem.Allocator, x: f64, conv: u8, prec_in: usize, alt: bool) std.mem.Allocator.Error![]const u8 {
    const upper = conv < 'a';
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

/// %a of the finite double `x` that is not negative, with no `0x`: the
/// bits of the double in hexadecimal and a binary exponent. Fewer than 13
/// decimals round half to even, and the first digit can become a 2. With
/// no precision, the zeros at the end go away.
fn hex(a: std.mem.Allocator, x: f64, prec: ?usize, alt: bool, upper: bool) std.mem.Allocator.Error![]const u8 {
    const bits: u64 = @bitCast(x);
    const e: i32 = @intCast(bits >> 52);
    var m = bits & ((1 << 52) - 1);
    const count = prec orelse if (m == 0) 0 else 13 - @ctz(m) / 4;
    if (e != 0) m |= 1 << 52;
    if (count < 13) {
        const shift: u6 = @intCast(4 * (13 - count));
        const half = @as(u64, 1) << (shift - 1);
        // One less than a half rounds an even digit down at a half.
        m = (m + half - 1 + (m >> shift & 1)) >> shift << shift;
    }
    const dot: usize = @intFromBool(alt or count > 0);
    const end = 1 + dot + count;
    const out = try a.alloc(u8, end + 6);
    @memset(out[0..end], '0');
    out[0] += @intCast(m >> 52);
    if (dot > 0) out[1] = '.';
    for (out[1 + dot ..][0..@min(count, 13)], 0..) |*c, k| {
        c.* = std.fmt.digitToChar(@intCast(m >> @intCast(48 - 4 * k) & 15), if (upper) .upper else .lower);
    }
    const exp: i32 = if (x == 0) 0 else @as(i32, @max(e, 1)) - 1023;
    const t = std.fmt.bufPrint(out[end..], "p{c}{d}", .{ @as(u8, if (exp < 0) '-' else '+'), @abs(exp) }) catch unreachable;
    return out[0 .. end + t.len];
}
