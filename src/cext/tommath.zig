//! The bignum functions of Tcl 9 (ztcl#1363): the functions of the table
//! `tclTomMathStubs` of `tclTomMathDecls.h`, with the names `TclBN_mp_*`,
//! and the slots of the public table that take an `mp_int`
//! (`Tcl_NewBignumObj`, `Tcl_GetBignumFromObj`, and the others).
//!
//! An `mp_int` has the layout of `tclTomMath.h` with `TCL_NO_TOMMATH_H`:
//! `used`, `alloc`, and `sign` (each an `int`), then `dp`, an array of
//! `mp_digit` (a `size_t`). Each digit holds 60 bits on a 64-bit target
//! and 28 on a 32-bit one, as in libtommath with `MP_64BIT` and
//! `MP_32BIT`. At 8.6 a digit is an `unsigned int` with 28 bits on each
//! target, as `tclTomMath.h` of 8.6 has it (ztcl#1968). The digits are ours: a caller reads `sign`, and `used` for
//! zero, and calls the functions for the rest.
//!
//! Each operation reads its operands into `std.math.big.int.Managed`,
//! computes the result, and writes its digits, as `src/bigint.zig` does
//! for the scripts. A big integer of a script is the text of its decimal
//! value, so `Tcl_NewBignumObj` gives an int when the value fits in 64
//! bits, and its decimal text when it does not.
//!
//! The names and the slot numbers come from `tclTomMath.decls` of Tcl
//! 9.0.5, the same in 9.1.0. At 8.6 libztcl exports only the five
//! functions of `names86`, the ones that a `_tkinter` of 8.6 imports, and
//! the slots of the public table (ztcl#1968).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const abi = @import("abi.zig");
const obj = @import("obj.zig");
const va = @import("va.zig");

const Obj = obj.Obj;
const Interp = obj.Interp;
const Big = std.math.big.int.Managed;
const Limb = std.math.big.Limb;
const limb_bits = @bitSizeOf(Limb);
const gpa = std.heap.c_allocator;

/// `mp_digit`: at 9 a `size_t` (`TCL_NO_TOMMATH_H`), at 8.6 an
/// `unsigned int` on each target (`MP_28BIT` of `tclTomMath.h` of 8.6).
pub const Digit = if (abi.version == .@"8.6") c_uint else usize;
/// `MP_DIGIT_BIT`.
pub const digit_bits: std.math.Log2Int(Digit) = if (@bitSizeOf(Digit) == 64) 60 else 28;
const digit_mask: Digit = (@as(Digit, 1) << digit_bits) - 1;

/// `mp_int`.
pub const MpInt = extern struct {
    used: c_int,
    alloc: c_int,
    sign: c_int,
    dp: ?[*]Digit,
};

const OKAY: c_int = 0;
const VAL: c_int = -3;
const MEM: c_int = -2;
const BUF: c_int = -5;
const ZPOS: c_int = 0;
const NEG: c_int = 1;

/// The count of digits of a new `mp_int`, as `MP_DEFAULT_DIGIT_COUNT`.
const default_digits = 8;

fn errOf(e: anyerror) c_int {
    return switch (e) {
        error.OutOfMemory => MEM,
        else => VAL,
    };
}

// ---- Digits ----

fn digits(a: *const MpInt) []Digit {
    const n: usize = @intCast(a.used);
    return if (a.dp) |p| p[0..n] else &.{};
}

/// Gives `a` room for `n` digits; the new digits are zero.
fn growTo(a: *MpInt, n: usize) c_int {
    const have: usize = @intCast(@max(a.alloc, 0));
    if (a.dp != null and have >= n) return OKAY;
    const want = @max(n, default_digits);
    const raw = std.c.realloc(@ptrCast(a.dp), want * @sizeOf(Digit)) orelse return MEM;
    const p: [*]Digit = @ptrCast(@alignCast(raw));
    @memset(p[have..want], 0);
    a.dp = p;
    a.alloc = @intCast(want);
    return OKAY;
}

/// Drops the zero digits at the top, as `mp_clamp`. Zero is positive.
fn clamp(a: *MpInt) void {
    while (a.used > 0 and a.dp.?[@intCast(a.used - 1)] == 0) a.used -= 1;
    if (a.used == 0) a.sign = ZPOS;
}

/// The value of `a`, in a new `Managed` that the caller frees.
pub fn load(a: *const MpInt) !Big {
    const d = digits(a);
    const bits = d.len * digit_bits;
    const n = @max(1, (bits + limb_bits - 1) / limb_bits);
    var r = try Big.initCapacity(gpa, n);
    @memset(r.limbs[0..n], 0);
    for (d, 0..) |x, i| putBits(r.limbs[0..n], i * digit_bits, x & digit_mask, digit_bits);
    r.normalize(n);
    r.setSign(a.sign != NEG or r.eqlZero());
    return r;
}

/// Writes the value `b` in `a`.
fn store(a: *MpInt, b: *const Big) c_int {
    const bits = b.bitCountAbs();
    const n = (bits + digit_bits - 1) / digit_bits;
    if (growTo(a, n) != OKAY) return MEM;
    const limbs = b.limbs[0..b.len()];
    const p = a.dp.?;
    for (0..n) |i| p[i] = getBits(limbs, i * digit_bits, digit_bits);
    @memset(p[n..@intCast(a.alloc)], 0);
    a.used = @intCast(n);
    a.sign = if (b.isPositive()) ZPOS else NEG;
    clamp(a);
    return OKAY;
}

fn putBits(limbs: []Limb, at: usize, v: Digit, n: usize) void {
    for (0..n) |k| {
        if ((v >> @intCast(k)) & 1 == 0) continue;
        const bit = at + k;
        limbs[bit / limb_bits] |= @as(Limb, 1) << @intCast(bit % limb_bits);
    }
}

fn getBits(limbs: []const Limb, at: usize, n: usize) Digit {
    var v: Digit = 0;
    for (0..n) |k| {
        const bit = at + k;
        if (bit / limb_bits >= limbs.len) break;
        if ((limbs[bit / limb_bits] >> @intCast(bit % limb_bits)) & 1 != 0) v |= @as(Digit, 1) << @intCast(k);
    }
    return v;
}

/// Runs `f(&r, &x, &y)` with the values of `a` and `b` and writes `r` in
/// `c`. `c` may be `a` or `b`.
fn op2(a: *const MpInt, b: *const MpInt, c: *MpInt, comptime f: anytype) c_int {
    var x = load(a) catch |e| return errOf(e);
    defer x.deinit();
    var y = load(b) catch |e| return errOf(e);
    defer y.deinit();
    var r = Big.init(gpa) catch |e| return errOf(e);
    defer r.deinit();
    f(&r, &x, &y) catch |e| return errOf(e);
    return store(c, &r);
}

fn bigOf(v: anytype) !Big {
    var r = try Big.init(gpa);
    try r.set(v);
    return r;
}

/// Runs `f(&r, &x, &y)` with `y` the value `b`.
fn opD(a: *const MpInt, b: anytype, c: *MpInt, comptime f: anytype) c_int {
    var x = load(a) catch |e| return errOf(e);
    defer x.deinit();
    var y = bigOf(b) catch |e| return errOf(e);
    defer y.deinit();
    var r = Big.init(gpa) catch |e| return errOf(e);
    defer r.deinit();
    f(&r, &x, &y) catch |e| return errOf(e);
    return store(c, &r);
}

fn orderOf(o: std.math.Order) c_int {
    return switch (o) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

/// The value of `|a| mod 2^b`.
fn lowBits(r: *Big, x: *const Big, b: usize) !void {
    try r.copy(x.toConst());
    r.abs();
    const n = (b + limb_bits - 1) / limb_bits;
    if (r.len() <= n and r.bitCountAbs() <= b) return;
    try r.ensureCapacity(n);
    if (b % limb_bits != 0) r.limbs[n - 1] &= (@as(Limb, 1) << @intCast(b % limb_bits)) - 1;
    r.normalize(@max(n, 1));
    if (n == 0) try r.set(0);
}

// ---- The table ----

pub const slots = struct {
    pub fn TclBN_epoch() callconv(.c) c_int {
        return 0;
    }

    pub fn TclBN_revision() callconv(.c) c_int {
        return 0;
    }

    pub fn TclBN_mp_add(a: *const MpInt, b: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return op2(a, b, c, Big.add);
    }

    pub fn TclBN_mp_add_d(a: *const MpInt, b: Digit, c: *MpInt) callconv(.c) c_int {
        return opD(a, b, c, Big.add);
    }

    pub fn TclBN_mp_and(a: *const MpInt, b: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return op2(a, b, c, Big.bitAnd);
    }

    pub fn TclBN_mp_clamp(a: *MpInt) callconv(.c) void {
        clamp(a);
    }

    pub fn TclBN_mp_clear(a: *MpInt) callconv(.c) void {
        if (a.dp) |p| std.c.free(p);
        a.* = .{ .used = 0, .alloc = 0, .sign = ZPOS, .dp = null };
    }

    pub const TclBN_mp_clear_multi = if (va.own) va.Stub(1, "ztcl_va_mp_clear_multi").f else clearMulti;

    pub fn TclBN_mp_cmp(a: *const MpInt, b: *const MpInt) callconv(.c) c_int {
        if (a.sign != b.sign) return if (a.sign == NEG) -1 else 1;
        const m = TclBN_mp_cmp_mag(a, b);
        return if (a.sign == NEG) -m else m;
    }

    pub fn TclBN_mp_cmp_d(a: *const MpInt, b: Digit) callconv(.c) c_int {
        if (a.sign == NEG) return -1;
        var x = load(a) catch return -1;
        defer x.deinit();
        var y = bigOf(b) catch return -1;
        defer y.deinit();
        return orderOf(x.order(y));
    }

    pub fn TclBN_mp_cmp_mag(a: *const MpInt, b: *const MpInt) callconv(.c) c_int {
        const x = digits(a);
        const y = digits(b);
        if (x.len != y.len) return if (x.len < y.len) -1 else 1;
        var i = x.len;
        while (i > 0) {
            i -= 1;
            if (x[i] != y[i]) return if (x[i] < y[i]) -1 else 1;
        }
        return 0;
    }

    pub fn TclBN_mp_copy(a: *const MpInt, b: *MpInt) callconv(.c) c_int {
        if (a == b) return OKAY;
        const n: usize = @intCast(a.used);
        if (growTo(b, n) != OKAY) return MEM;
        const p = b.dp.?;
        if (n > 0) @memcpy(p[0..n], a.dp.?[0..n]);
        @memset(p[n..@intCast(b.alloc)], 0);
        b.used = a.used;
        b.sign = a.sign;
        return OKAY;
    }

    pub fn TclBN_mp_count_bits(a: *const MpInt) callconv(.c) c_int {
        const d = digits(a);
        if (d.len == 0) return 0;
        const top = d[d.len - 1];
        return @intCast((d.len - 1) * digit_bits + (@bitSizeOf(Digit) - @clz(top)));
    }

    pub fn TclBN_mp_div(a: *const MpInt, b: *const MpInt, q: ?*MpInt, r: ?*MpInt) callconv(.c) c_int {
        if (b.used == 0) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var y = load(b) catch |e| return errOf(e);
        defer y.deinit();
        var qq = Big.init(gpa) catch |e| return errOf(e);
        defer qq.deinit();
        var rr = Big.init(gpa) catch |e| return errOf(e);
        defer rr.deinit();
        Big.divTrunc(&qq, &rr, &x, &y) catch |e| return errOf(e);
        if (q) |p| if (store(p, &qq) != OKAY) return MEM;
        if (r) |p| if (store(p, &rr) != OKAY) return MEM;
        return OKAY;
    }

    /// The remainder is the one of the magnitude of `a`, as libtommath
    /// gives it.
    pub fn TclBN_mp_div_d(a: *const MpInt, b: Digit, q: ?*MpInt, r: ?*Digit) callconv(.c) c_int {
        if (b == 0) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var y = bigOf(b) catch |e| return errOf(e);
        defer y.deinit();
        var qq = Big.init(gpa) catch |e| return errOf(e);
        defer qq.deinit();
        var rr = Big.init(gpa) catch |e| return errOf(e);
        defer rr.deinit();
        Big.divTrunc(&qq, &rr, &x, &y) catch |e| return errOf(e);
        if (r) |p| {
            rr.abs();
            p.* = rr.toInt(Digit) catch 0;
        }
        if (q) |p| return store(p, &qq);
        return OKAY;
    }

    pub fn TclBN_mp_div_2(a: *const MpInt, q: *MpInt) callconv(.c) c_int {
        return TclBN_mp_div_2d(a, 1, q, null);
    }

    /// `q` is `a / 2^b` toward zero, and `r` is `a mod 2^b` with the sign
    /// of `a`.
    pub fn TclBN_mp_div_2d(a: *const MpInt, b: c_int, q: ?*MpInt, r: ?*MpInt) callconv(.c) c_int {
        if (b < 0) return VAL;
        const shift: usize = @intCast(b);
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        const neg = !x.isPositive();
        if (r) |p| {
            var rr = Big.init(gpa) catch |e| return errOf(e);
            defer rr.deinit();
            lowBits(&rr, &x, shift) catch |e| return errOf(e);
            if (neg and !rr.eqlZero()) rr.negate();
            if (store(p, &rr) != OKAY) return MEM;
        }
        if (q) |p| {
            x.abs();
            var qq = Big.init(gpa) catch |e| return errOf(e);
            defer qq.deinit();
            qq.shiftRight(&x, shift) catch |e| return errOf(e);
            if (neg and !qq.eqlZero()) qq.negate();
            return store(p, &qq);
        }
        return OKAY;
    }

    pub fn TclBN_mp_exch(a: *MpInt, b: *MpInt) callconv(.c) void {
        std.mem.swap(MpInt, a, b);
    }

    pub fn TclBN_mp_expt_n(a: *const MpInt, b: c_int, c: *MpInt) callconv(.c) c_int {
        if (b < 0) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var r = Big.init(gpa) catch |e| return errOf(e);
        defer r.deinit();
        r.pow(&x, @intCast(b)) catch |e| return errOf(e);
        return store(c, &r);
    }

    pub fn TclBN_mp_grow(a: *MpInt, size: c_int) callconv(.c) c_int {
        if (size < 0) return VAL;
        return growTo(a, @intCast(size));
    }

    pub fn TclBN_mp_init(a: *MpInt) callconv(.c) c_int {
        return TclBN_mp_init_size(a, default_digits);
    }

    pub fn TclBN_mp_init_copy(a: *MpInt, b: *const MpInt) callconv(.c) c_int {
        const rc = TclBN_mp_init_size(a, b.used);
        if (rc != OKAY) return rc;
        return TclBN_mp_copy(b, a);
    }

    pub const TclBN_mp_init_multi = if (va.own) va.Stub(1, "ztcl_va_mp_init_multi").f else initMulti;

    pub fn TclBN_mp_init_set(a: *MpInt, b: Digit) callconv(.c) c_int {
        const rc = TclBN_mp_init(a);
        if (rc != OKAY) return rc;
        return setU(a, b);
    }

    pub fn TclBN_mp_init_size(a: *MpInt, size: c_int) callconv(.c) c_int {
        if (size < 0) return VAL;
        a.* = .{ .used = 0, .alloc = 0, .sign = ZPOS, .dp = null };
        return growTo(a, @intCast(@max(size, 1)));
    }

    /// Shifts left by `shift` digits.
    pub fn TclBN_mp_lshd(a: *MpInt, shift: c_int) callconv(.c) c_int {
        if (shift <= 0 or a.used == 0) return OKAY;
        const s: usize = @intCast(shift);
        const n: usize = @intCast(a.used);
        if (growTo(a, n + s) != OKAY) return MEM;
        const p = a.dp.?;
        std.mem.copyBackwards(Digit, p[s .. s + n], p[0..n]);
        @memset(p[0..s], 0);
        a.used = @intCast(n + s);
        return OKAY;
    }

    /// The result has the sign of `b`, as `mp_mod`.
    pub fn TclBN_mp_mod(a: *const MpInt, b: *const MpInt, r: *MpInt) callconv(.c) c_int {
        if (b.used == 0) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var y = load(b) catch |e| return errOf(e);
        defer y.deinit();
        var qq = Big.init(gpa) catch |e| return errOf(e);
        defer qq.deinit();
        var rr = Big.init(gpa) catch |e| return errOf(e);
        defer rr.deinit();
        Big.divFloor(&qq, &rr, &x, &y) catch |e| return errOf(e);
        return store(r, &rr);
    }

    pub fn TclBN_mp_mod_2d(a: *const MpInt, b: c_int, r: *MpInt) callconv(.c) c_int {
        return TclBN_mp_div_2d(a, b, null, r);
    }

    pub fn TclBN_mp_mul(a: *const MpInt, b: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return op2(a, b, c, Big.mul);
    }

    pub fn TclBN_mp_mul_d(a: *const MpInt, b: Digit, c: *MpInt) callconv(.c) c_int {
        return opD(a, b, c, Big.mul);
    }

    pub fn TclBN_mp_mul_2(a: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return TclBN_mp_mul_2d(a, 1, c);
    }

    pub fn TclBN_mp_mul_2d(a: *const MpInt, d: c_int, c: *MpInt) callconv(.c) c_int {
        if (d < 0) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var r = Big.init(gpa) catch |e| return errOf(e);
        defer r.deinit();
        r.shiftLeft(&x, @intCast(d)) catch |e| return errOf(e);
        return store(c, &r);
    }

    pub fn TclBN_mp_neg(a: *const MpInt, b: *MpInt) callconv(.c) c_int {
        const rc = TclBN_mp_copy(a, b);
        if (rc != OKAY) return rc;
        b.sign = if (b.used == 0 or a.sign == NEG) ZPOS else NEG;
        return OKAY;
    }

    pub fn TclBN_mp_or(a: *const MpInt, b: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return op2(a, b, c, Big.bitOr);
    }

    /// The size counts the sign and the NUL.
    pub fn TclBN_mp_radix_size(a: *const MpInt, radix: c_int, size: *c_int) callconv(.c) c_int {
        const t = radixText(a, radix) catch |e| return errOf(e);
        defer gpa.free(t);
        size.* = @intCast(t.len + 1);
        return OKAY;
    }

    pub fn TclBN_mp_read_radix(a: *MpInt, str: [*:0]const u8, radix: c_int) callconv(.c) c_int {
        TclBN_mp_zero(a);
        if (radix < 2 or radix > 64) return VAL;
        var s = std.mem.span(str);
        const neg = s.len > 0 and s[0] == '-';
        if (neg or (s.len > 0 and s[0] == '+')) s = s[1..];
        // The digits end at a NUL, a CR, or a LF, as in libtommath.
        const end = std.mem.indexOfAny(u8, s, "\r\n") orelse s.len;
        var r = parseDigits(s[0..end], @intCast(radix)) catch |e| return errOf(e);
        defer r.deinit();
        if (neg and !r.eqlZero()) r.negate();
        return store(a, &r);
    }

    /// Shifts right by `shift` digits.
    pub fn TclBN_mp_rshd(a: *MpInt, shift: c_int) callconv(.c) void {
        if (shift <= 0) return;
        const s: usize = @intCast(shift);
        const n: usize = @intCast(a.used);
        if (s >= n) {
            TclBN_mp_zero(a);
            return;
        }
        const p = a.dp.?;
        std.mem.copyForwards(Digit, p[0 .. n - s], p[s..n]);
        @memset(p[n - s .. n], 0);
        a.used = @intCast(n - s);
    }

    pub fn TclBN_mp_shrink(a: *MpInt) callconv(.c) c_int {
        const want: usize = @intCast(@max(a.used, 1));
        if (a.dp == null or a.alloc == want) return OKAY;
        const raw = std.c.realloc(@ptrCast(a.dp), want * @sizeOf(Digit)) orelse return MEM;
        a.dp = @ptrCast(@alignCast(raw));
        a.alloc = @intCast(want);
        return OKAY;
    }

    pub fn TclBN_mp_sqrt(a: *const MpInt, b: *MpInt) callconv(.c) c_int {
        if (a.sign == NEG) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var r = Big.init(gpa) catch |e| return errOf(e);
        defer r.deinit();
        r.sqrt(&x) catch |e| return errOf(e);
        return store(b, &r);
    }

    pub fn TclBN_mp_sub(a: *const MpInt, b: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return op2(a, b, c, Big.sub);
    }

    pub fn TclBN_mp_sub_d(a: *const MpInt, b: Digit, c: *MpInt) callconv(.c) c_int {
        return opD(a, b, c, Big.sub);
    }

    pub fn TclBN_mp_ubin_size(a: *const MpInt) callconv(.c) usize {
        const bits: usize = @intCast(TclBN_mp_count_bits(a));
        return (bits + 7) / 8;
    }

    pub fn TclBN_mp_xor(a: *const MpInt, b: *const MpInt, c: *MpInt) callconv(.c) c_int {
        return op2(a, b, c, Big.bitXor);
    }

    pub fn TclBN_mp_zero(a: *MpInt) callconv(.c) void {
        if (a.dp) |p| @memset(p[0..@intCast(a.alloc)], 0);
        a.used = 0;
        a.sign = ZPOS;
    }

    /// The count of zero bits below the lowest bit 1; 0 for zero.
    pub fn TclBN_mp_cnt_lsb(a: *const MpInt) callconv(.c) c_int {
        const d = digits(a);
        for (d, 0..) |x, i| {
            if (x != 0) return @intCast(i * digit_bits + @ctz(x));
        }
        return 0;
    }

    pub fn TclBN_mp_init_i64(a: *MpInt, v: i64) callconv(.c) c_int {
        const rc = TclBN_mp_init(a);
        if (rc != OKAY) return rc;
        TclBN_mp_set_i64(a, v);
        return OKAY;
    }

    pub fn TclBN_mp_init_u64(a: *MpInt, v: u64) callconv(.c) c_int {
        const rc = TclBN_mp_init(a);
        if (rc != OKAY) return rc;
        TclBN_mp_set_u64(a, v);
        return OKAY;
    }

    pub fn TclBN_mp_set_u64(a: *MpInt, v: u64) callconv(.c) void {
        _ = setU(a, v);
    }

    pub fn TclBN_mp_get_mag_u64(a: *const MpInt) callconv(.c) u64 {
        var v: u64 = 0;
        const d = digits(a);
        var i = d.len;
        while (i > 0) {
            i -= 1;
            v = (v << digit_bits) | @as(u64, d[i]);
        }
        return v;
    }

    pub fn TclBN_mp_set_i64(a: *MpInt, v: i64) callconv(.c) void {
        _ = setU(a, @abs(v));
        if (v < 0) a.sign = NEG;
    }

    /// Reads `count` words of `size` bytes from `op`, each with `nails`
    /// unused bits at its top.
    pub fn TclBN_mp_unpack(rop: *MpInt, count: usize, order: c_int, size: usize, endian: c_int, nails: usize, op: *const anyopaque) callconv(.c) c_int {
        if (nails >= size * 8) return VAL;
        const per = size * 8 - nails;
        const in: [*]const u8 = @ptrCast(op);
        const total = count * per;
        const n = @max(1, (total + limb_bits - 1) / limb_bits);
        var r = Big.initCapacity(gpa, n) catch |e| return errOf(e);
        defer r.deinit();
        @memset(r.limbs[0..n], 0);
        for (0..count) |k| {
            // Word k from the least significant one.
            const w = if (order == -1) k else count - 1 - k;
            for (0..size) |j| {
                // Byte j from the least significant one.
                const at = if (byteLittle(endian)) j else size - 1 - j;
                const byte = in[w * size + at];
                const first = j * 8;
                if (first >= per) break;
                const take = @min(8, per - first);
                putBits(r.limbs[0..n], k * per + first, byte & ((@as(u16, 1) << @intCast(take)) - 1), take);
            }
        }
        r.normalize(n);
        return store(rop, &r);
    }

    pub fn TclBN_mp_pack(rop: *anyopaque, maxcount: usize, written: ?*usize, order: c_int, size: usize, endian: c_int, nails: usize, op: *const MpInt) callconv(.c) c_int {
        if (nails >= size * 8) return VAL;
        const count = TclBN_mp_pack_count(op, nails, size);
        if (count > maxcount) return BUF;
        const per = size * 8 - nails;
        var x = load(op) catch |e| return errOf(e);
        defer x.deinit();
        const limbs = x.limbs[0..x.len()];
        const out: [*]u8 = @ptrCast(rop);
        @memset(out[0 .. count * size], 0);
        for (0..count) |k| {
            const w = if (order == -1) k else count - 1 - k;
            for (0..size) |j| {
                const first = j * 8;
                if (first >= per) break;
                const take = @min(8, per - first);
                const at = if (byteLittle(endian)) j else size - 1 - j;
                out[w * size + at] = @intCast(getBits(limbs, k * per + first, take));
            }
        }
        if (written) |p| p.* = count;
        return OKAY;
    }

    /// The result is `-floor(-a / 2^b)` for a negative `a`: the shift of
    /// two's complement.
    pub fn TclBN_mp_signed_rsh(a: *const MpInt, b: c_int, c: *MpInt) callconv(.c) c_int {
        if (b < 0) return VAL;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        var r = Big.init(gpa) catch |e| return errOf(e);
        defer r.deinit();
        r.shiftRight(&x, @intCast(b)) catch |e| return errOf(e);
        return store(c, &r);
    }

    pub fn TclBN_mp_pack_count(a: *const MpInt, nails: usize, size: usize) callconv(.c) usize {
        const per = size * 8 - nails;
        const bits: usize = @intCast(TclBN_mp_count_bits(a));
        return (bits + per - 1) / per;
    }

    /// `mp_unsigned_bin_size` of 8.6: `mp_ubin_size`.
    pub fn TclBN_mp_unsigned_bin_size(a: *const MpInt) callconv(.c) usize {
        return TclBN_mp_ubin_size(a);
    }

    /// `mp_to_unsigned_bin_n` of 8.6: `MP_VAL` when `outlen` is less than
    /// the size, as in `tclStubInit.c` of 8.6.16, else the bytes and their
    /// count in `outlen`.
    pub fn TclBN_mp_to_unsigned_bin_n(a: *const MpInt, b: [*]u8, outlen: *c_ulong) callconv(.c) c_int {
        const n = TclBN_mp_ubin_size(a);
        if (outlen.* < n) return VAL;
        outlen.* = @intCast(n);
        return TclBN_mp_to_ubin(a, b, n, null);
    }

    /// The magnitude of `a` in big-endian bytes.
    pub fn TclBN_mp_to_ubin(a: *const MpInt, buf: [*]u8, maxlen: usize, written: ?*usize) callconv(.c) c_int {
        const n = TclBN_mp_ubin_size(a);
        if (n > maxlen) return BUF;
        var x = load(a) catch |e| return errOf(e);
        defer x.deinit();
        const limbs = x.limbs[0..x.len()];
        for (0..n) |i| buf[n - 1 - i] = @intCast(getBits(limbs, i * 8, 8));
        if (written) |p| p.* = n;
        return OKAY;
    }

    /// The text of `a` with its sign and a NUL; `written` counts the NUL.
    pub fn TclBN_mp_to_radix(a: *const MpInt, str: [*]u8, maxlen: usize, written: ?*usize, radix: c_int) callconv(.c) c_int {
        const t = radixText(a, radix) catch |e| return errOf(e);
        defer gpa.free(t);
        if (t.len + 1 > maxlen) return BUF;
        @memcpy(str[0..t.len], t);
        str[t.len] = 0;
        if (written) |p| p.* = t.len + 1;
        return OKAY;
    }

    // ---- The slots of the public table ----

    /// Makes an object of the value of `v` and clears `v`.
    pub fn Tcl_NewBignumObj(v: *MpInt) callconv(.c) *Obj {
        const o = obj.Tcl_NewObj();
        setObj(o, v);
        return o;
    }

    pub fn Tcl_SetBignumObj(o: *Obj, v: *MpInt) callconv(.c) void {
        if (o.refCount > 1) obj.panicText("Tcl_SetBignumObj called with shared object");
        setObj(o, v);
    }

    /// Initializes `v` with the integer value of `o`.
    pub fn Tcl_GetBignumFromObj(interp: ?*Interp, o: *Obj, v: *MpInt) callconv(.c) c_int {
        var w: i64 = 0;
        if (obj.Tcl_GetWideIntFromObj(null, o, &w) == obj.OK) {
            return if (TclBN_mp_init_i64(v, w) == OKAY) obj.OK else obj.ERROR;
        }
        var b = parseInteger(obj.text(o)) orelse return obj.expected(interp, "integer", o);
        defer b.deinit();
        if (TclBN_mp_init(v) != OKAY or store(v, &b) != OKAY) return obj.ERROR;
        return obj.OK;
    }

    pub fn Tcl_TakeBignumFromObj(interp: ?*Interp, o: *Obj, v: *MpInt) callconv(.c) c_int {
        return Tcl_GetBignumFromObj(interp, o, v);
    }

    /// Initializes `v` with the integer part of `d`.
    pub fn Tcl_InitBignumFromDouble(interp: ?*Interp, d: f64, v: *MpInt) callconv(.c) c_int {
        if (std.math.isNan(d) or std.math.isInf(d)) {
            if (interp) |ip| {
                obj.setResultText(ip, "integer value too large to represent");
                obj.setCodeWords(ip, &.{ "ARITH", "IOVERFLOW", "integer value too large to represent" });
            }
            return obj.ERROR;
        }
        var b = floatInt(@trunc(d)) catch return obj.ERROR;
        defer b.deinit();
        if (TclBN_mp_init(v) != OKAY or store(v, &b) != OKAY) return obj.ERROR;
        return obj.OK;
    }
};

/// The integer `t`, a double with no fraction: its 53-bit mantissa,
/// shifted by its exponent.
fn floatInt(t: f64) !Big {
    const fr = std.math.frexp(t);
    // t = m * 2^e with |m| below 2^53.
    const m: i64 = @intFromFloat(std.math.ldexp(fr.significand, 53));
    const e: i32 = fr.exponent - 53;
    var r = try bigOf(m);
    errdefer r.deinit();
    if (e > 0) {
        try r.shiftLeft(&r, @intCast(e));
    } else if (e < 0) {
        const neg = m < 0;
        r.abs();
        try r.shiftRight(&r, @intCast(-e));
        if (neg) r.negate();
    }
    return r;
}

fn setU(a: *MpInt, v: u64) c_int {
    const n = (64 + @as(usize, digit_bits) - 1) / digit_bits;
    if (growTo(a, n) != OKAY) return MEM;
    const p = a.dp.?;
    @memset(p[0..@intCast(a.alloc)], 0);
    var x = v;
    var i: usize = 0;
    while (x != 0) : (i += 1) {
        p[i] = @intCast(x & digit_mask);
        x = if (digit_bits >= 64) 0 else x >> digit_bits;
    }
    a.used = @intCast(i);
    a.sign = ZPOS;
    return OKAY;
}

fn byteLittle(endian: c_int) bool {
    return switch (endian) {
        -1 => true,
        1 => false,
        else => builtin.cpu.arch.endian() == .little,
    };
}

/// The digits of libtommath: case does not count up to base 36.
fn digitValue(c: u8, radix: u8) ?u8 {
    const v: u8 = switch (c) {
        '0'...'9' => c - '0',
        'A'...'Z' => c - 'A' + 10,
        'a'...'z' => if (radix <= 36) c - 'a' + 10 else c - 'a' + 36,
        '+' => 62,
        '/' => 63,
        else => return null,
    };
    return if (v < radix) v else null;
}

const digit_chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz+/";

fn parseDigits(s: []const u8, radix: u8) !Big {
    var r = try Big.init(gpa);
    errdefer r.deinit();
    var m = try Big.init(gpa);
    defer m.deinit();
    var chunk = try Big.init(gpa);
    defer chunk.deinit();
    var i: usize = 0;
    while (i < s.len) {
        // Up to 8 digits at once: radix^8 fits in 64 bits.
        var acc: u64 = 0;
        var scale: u64 = 1;
        var k: usize = 0;
        while (k < 8 and i < s.len) : ({
            k += 1;
            i += 1;
        }) {
            const v = digitValue(s[i], radix) orelse return error.InvalidDigit;
            acc = acc * radix + v;
            scale *= radix;
        }
        try m.set(scale);
        try chunk.mul(&r, &m);
        try m.set(acc);
        try r.add(&chunk, &m);
    }
    return r;
}

fn radixText(a: *const MpInt, radix: c_int) ![]u8 {
    if (radix < 2 or radix > 64) return error.InvalidRadix;
    var x = try load(a);
    defer x.deinit();
    if (radix <= 36) return x.toString(gpa, @intCast(radix), .upper);
    // libtommath writes the digits above 35 as a-z, +, and /.
    const neg = !x.isPositive();
    x.abs();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var q = try Big.init(gpa);
    defer q.deinit();
    var r = try Big.init(gpa);
    defer r.deinit();
    var d = try bigOf(radix);
    defer d.deinit();
    while (true) {
        try Big.divTrunc(&q, &r, &x, &d);
        try out.append(gpa, digit_chars[r.toInt(usize) catch 0]);
        x.swap(&q);
        if (x.eqlZero()) break;
    }
    if (neg) try out.append(gpa, '-');
    std.mem.reverse(u8, out.items);
    return out.toOwnedSlice(gpa);
}

/// The value of an integer of Tcl 9: white space, a sign, a prefix 0x,
/// 0o, 0b, or 0d, and `_` between digits. Null for other text.
pub fn parseInteger(text: []const u8) ?Big {
    var s = std.mem.trim(u8, text, " \t\n\r\x0b\x0c");
    var neg = false;
    if (s.len > 0 and (s[0] == '-' or s[0] == '+')) {
        neg = s[0] == '-';
        s = s[1..];
    }
    var radix: u8 = 10;
    if (s.len > 2 and s[0] == '0') {
        switch (s[1]) {
            'x', 'X' => radix = 16,
            'o', 'O' => radix = 8,
            'b', 'B' => radix = 2,
            'd', 'D' => radix = 10,
            else => {},
        }
        if (std.ascii.isAlphabetic(s[1])) s = s[2..];
    }
    if (s.len == 0 or s[0] == '_' or s[s.len - 1] == '_') return null;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    for (s) |c| {
        if (c == '_') continue;
        if (digitValue(c, radix) == null or (radix <= 36 and c > 'z')) return null;
        buf.append(gpa, c) catch return null;
    }
    var b = parseDigits(buf.items, radix) catch return null;
    if (neg and !b.eqlZero()) b.negate();
    return b;
}

/// Sets `o` to the value of `v`: an int when it fits in 64 bits, else
/// the decimal text. Clears `v`.
fn setObj(o: *Obj, v: *MpInt) void {
    defer slots.TclBN_mp_clear(v);
    var b = load(v) catch obj.panicText("out of memory");
    defer b.deinit();
    if (b.toInt(i64)) |w| {
        obj.Tcl_SetWideIntObj(o, w);
        return;
    } else |_| {}
    const t = b.toString(gpa, 10, .lower) catch obj.panicText("out of memory");
    defer gpa.free(t);
    obj.setBignumText(o, t);
}

fn clearMulti(a: *MpInt, ...) callconv(.c) void {
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    slots.TclBN_mp_clear(a);
    while (@cVaArg(&ap, ?*MpInt)) |p| slots.TclBN_mp_clear(p);
}

fn initMulti(a: *MpInt, ...) callconv(.c) c_int {
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    if (slots.TclBN_mp_init(a) != OKAY) return MEM;
    while (@cVaArg(&ap, ?*MpInt)) |p| {
        if (slots.TclBN_mp_init(p) != OKAY) return MEM;
    }
    return OKAY;
}

fn clearMultiVA(a: *MpInt, list: obj.VaArg) callconv(.c) void {
    var arg = list;
    const ap = obj.vaList(&arg);
    slots.TclBN_mp_clear(a);
    while (va.arg(ap, ?*MpInt)) |p| slots.TclBN_mp_clear(p);
}

fn initMultiVA(a: *MpInt, list: obj.VaArg) callconv(.c) c_int {
    var arg = list;
    const ap = obj.vaList(&arg);
    if (slots.TclBN_mp_init(a) != OKAY) return MEM;
    while (va.arg(ap, ?*MpInt)) |p| {
        if (slots.TclBN_mp_init(p) != OKAY) return MEM;
    }
    return OKAY;
}

comptime {
    if (va.exports and abi.version != .@"8.6") {
        va.exportBody(&clearMultiVA, "ztcl_va_mp_clear_multi");
        va.exportBody(&initMultiVA, "ztcl_va_mp_init_multi");
    }
}

pub const names = @import("tommath_names.zig").names;

/// The bignum functions of the table of 8.6 that `_tkinter` imports, the
/// exports of libztcl at 8.6 (ztcl#1968).
pub const names86 = [_][]const u8{ "TclBN_mp_init", "TclBN_mp_clear", "TclBN_mp_read_radix", "TclBN_mp_to_unsigned_bin_n", "TclBN_mp_unsigned_bin_size" };
/// `tclTomMathStubs`: the client data of the package `tcl::tommath`.
pub const table: if (abi.version == .@"8.6") void else extern struct {
    magic: c_int,
    hooks: ?*const anyopaque,
    slots: [names.len]?*const anyopaque,
} = if (abi.version == .@"8.6") {} else .{
    .magic = @import("table.zig").magic,
    .hooks = null,
    .slots = blk: {
        var out: [names.len]?*const anyopaque = undefined;
        for (names, 0..) |n, i| out[i] = if (n) |nm| @ptrCast(&@field(slots, nm)) else null;
        break :blk out;
    },
};
