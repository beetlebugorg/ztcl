//! The gamma function of doubles, near correctly rounded, with the same
//! bits on each target (#2515). It is our own code from the math, in
//! double-double arithmetic (a value is hi + lo, about 106 bits): each
//! product of two doubles is exact with `@mulAdd`, which Zig emulates
//! on a target with no fma, so each target gives the same bits.
//!
//!   - x >= 0.5: gamma(x) = gamma(z) / (x (x+1) ... (z-1)), with
//!     z = x + n >= 40 and log gamma(z) from the series of Stirling:
//!     (z - 1/2) log z - z + log(2 pi)/2 + sum B(2k) / (2k (2k-1) z^(2k-1)).
//!     At z >= 40, 14 terms leave an error below 2^-110.
//!   - x < 0.5: the reflection gamma(x) = pi / (sin(pi x) gamma(1 - x)),
//!     with sin(pi f) of the part f of x in [-1/2, 1/2] from its series.
//!   - exp of a double-double: k = round(a / log 2), r = a - k log 2 with
//!     log 2 in three parts, expm1(r / 2^10) from its series, then ten
//!     steps of e^(2s) - 1 = p (p + 2). log of a double is `libm.log`
//!     with one step of Newton in double-double.
//!
//! The result is the double nearest hi + lo, times 2^k: exact for each
//! normal result, so the error is that of hi + lo, near 2^-100.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const libm = @import("libm.zig");

const DD = struct { hi: f64, lo: f64 };

const ln2_hi = 0x1.62e42fee00000p-1;
const ln2_mid = 0x1.a39ef35793c76p-33;
const ln2_lo = 0x1.cc01f97b57a08p-87;
/// The constant of Euler, for gamma(x) = 1/x - euler + O(x) at tiny x.
const euler = DD{ .hi = 0x1.2788cfc6fb619p-1, .lo = -0x1.6cb90701fbfabp-58 };
const inv_ln2 = 0x1.71547652b82fep+0;
const half_ln_2pi = DD{ .hi = 0x1.d67f1c864beb5p-1, .lo = -0x1.65b5a1b7ff5dfp-55 };
const pi = DD{ .hi = 0x1.921fb54442d18p+1, .lo = 0x1.1a62633145c07p-53 };
/// B(2k) / (2k (2k - 1)), k = 1, 2, ...: the terms of the series of
/// Stirling for log gamma.
const stirling = [_]DD{
    .{ .hi = 0x1.5555555555555p-4, .lo = 0x1.5555555555555p-58 },
    .{ .hi = -0x1.6c16c16c16c17p-9, .lo = 0x1.f49f49f49f49fp-64 },
    .{ .hi = 0x1.a01a01a01a01ap-11, .lo = 0x1.a01a01a01a01ap-71 },
    .{ .hi = -0x1.3813813813814p-11, .lo = 0x1.fb1fb1fb1fb20p-65 },
    .{ .hi = 0x1.b951e2b18ff23p-11, .lo = 0x1.5c3a9ce01b952p-65 },
    .{ .hi = -0x1.f6ab0d9993c7dp-10, .lo = 0x1.f82553c999b0ep-64 },
    .{ .hi = 0x1.a41a41a41a41ap-8, .lo = 0x1.0690690690690p-62 },
    .{ .hi = -0x1.e4286cb0f5398p-6, .lo = 0x1.1efcdab896745p-61 },
    .{ .hi = 0x1.6fe96381e0680p-3, .lo = -0x1.79e2405a71f88p-61 },
    .{ .hi = -0x1.6476701181f3ap+0, .lo = 0x1.24246319da678p-56 },
    .{ .hi = 0x1.ace44322ce006p+3, .lo = -0x1.62c2b1bbcdd32p-51 },
    .{ .hi = -0x1.39b2525cccc1bp+7, .lo = 0x1.52604768a30fcp-47 },
    .{ .hi = 0x1.12234e81b4e82p+11, .lo = -0x1.2c5f92c5f92c6p-43 },
    .{ .hi = -0x1.1a198ae1c4ab8p+15, .lo = 0x1.4c012227b696ep-41 },
};

fn fastTwoSum(a: f64, b: f64) DD {
    const s = a + b;
    return .{ .hi = s, .lo = b - (s - a) };
}

fn twoSum(a: f64, b: f64) DD {
    const s = a + b;
    const bb = s - a;
    return .{ .hi = s, .lo = (a - (s - bb)) + (b - bb) };
}

fn twoProd(a: f64, b: f64) DD {
    const p = a * b;
    return .{ .hi = p, .lo = @mulAdd(f64, a, b, -p) };
}

fn dd(a: f64) DD {
    return .{ .hi = a, .lo = 0 };
}

fn add(a: DD, b: DD) DD {
    const s = twoSum(a.hi, b.hi);
    const t = twoSum(a.lo, b.lo);
    const u = fastTwoSum(s.hi, s.lo + t.hi);
    return fastTwoSum(u.hi, u.lo + t.lo);
}

fn neg(a: DD) DD {
    return .{ .hi = -a.hi, .lo = -a.lo };
}

fn sub(a: DD, b: DD) DD {
    return add(a, neg(b));
}

fn mul(a: DD, b: DD) DD {
    const p = twoProd(a.hi, b.hi);
    return fastTwoSum(p.hi, p.lo + (a.hi * b.lo + a.lo * b.hi));
}

fn mulD(a: DD, b: f64) DD {
    const p = twoProd(a.hi, b);
    return fastTwoSum(p.hi, @mulAdd(f64, a.lo, b, p.lo));
}

fn div(a: DD, b: DD) DD {
    const q1 = a.hi / b.hi;
    const r1 = sub(a, mulD(b, q1));
    const q2 = r1.hi / b.hi;
    const r2 = sub(r1, mulD(b, q2));
    const q3 = r2.hi / b.hi;
    return add(fastTwoSum(q1, q2), dd(q3));
}

fn divD(a: DD, b: f64) DD {
    return div(a, dd(b));
}

fn scale(a: DD, k: i32) DD {
    return .{ .hi = std.math.ldexp(a.hi, k), .lo = std.math.ldexp(a.lo, k) };
}

/// e^a as m 2^k, with m near 1.
const Scaled = struct { m: DD, k: i32 };

fn expDD(a: DD) Scaled {
    const kf = @round(a.hi * inv_ln2);
    // k ln2_hi is exact: ln2_hi has 32 bits and |k| < 2^21.
    var r = twoSum(a.hi - kf * ln2_hi, a.lo);
    r = sub(r, mulD(.{ .hi = ln2_mid, .lo = ln2_lo }, kf));
    const s = scale(r, -10);
    // expm1(s) = s (1 + s/2 (1 + s/3 (1 + ...))), |s| < 2^-10.
    var p = dd(1);
    var i: f64 = 12;
    while (i >= 2) : (i -= 1) p = add(dd(1), divD(mul(s, p), i));
    p = mul(s, p);
    for (0..10) |_| p = mul(p, add(p, dd(2)));
    return .{ .m = add(dd(1), p), .k = @intFromFloat(kf) };
}

/// log a, for a > 0 and finite.
fn logDD(a: DD) DD {
    const y0 = libm.log(a.hi);
    // y = y0 + log(a e^-y0), and a e^-y0 = 1 + t with |t| near 2^-52.
    const e = expDD(dd(-y0));
    const t = sub(scale(mul(a, e.m), e.k), dd(1));
    return add(dd(y0), sub(t, mulD(mul(t, t), 0.5)));
}

/// log gamma(z) for z >= 40.
fn lgammaBig(z: DD) DD {
    const lz = logDD(z);
    var r = sub(mul(sub(z, dd(0.5)), lz), z);
    r = add(r, half_ln_2pi);
    const iz = div(dd(1), z);
    const iz2 = mul(iz, iz);
    var s = dd(0);
    var k: usize = stirling.len;
    while (k > 0) {
        k -= 1;
        s = add(stirling[k], mul(s, iz2));
    }
    return add(r, mul(s, iz));
}

/// gamma(x) as m 2^k, for x >= 0.5.
fn gammaRight(x: DD) Scaled {
    var z = x;
    var p = dd(1);
    while (z.hi < 40) {
        p = mul(p, z);
        z = add(z, dd(1));
    }
    const g = expDD(lgammaBig(z));
    return .{ .m = div(g.m, p), .k = g.k };
}

/// sin(pi f) for |f| <= 1/2.
fn sinPi(f: f64) DD {
    const u = mulD(pi, f);
    const uu = mul(u, u);
    // sin u = u (1 - u^2/(2 3) (1 - u^2/(4 5) (1 - ...))).
    var s = dd(1);
    var k: f64 = 26;
    while (k >= 2) : (k -= 2) s = sub(dd(1), divD(mul(uu, s), k * (k + 1)));
    return mul(u, s);
}

fn finish(r: Scaled) f64 {
    const m = r.m.hi + r.m.lo;
    return std.math.ldexp(m, r.k);
}

/// gamma(x) of a double that is not a positive integer: NaN for a
/// negative integer, +-inf past the range.
pub fn gamma(x: f64) f64 {
    if (std.math.isNan(x)) return x;
    if (std.math.isInf(x)) return if (x > 0) x else std.math.nan(f64);
    if (x == 0) return if (std.math.signbit(x)) -std.math.inf(f64) else std.math.inf(f64);
    if (x > 172) return std.math.inf(f64);
    // Near 0, gamma(x) = 1/x - euler + x (euler^2/2 + pi^2/12) + ...:
    // below 2^-60 the third term is past the last bit.
    if (@abs(x) < 0x1p-1024) return std.math.copysign(std.math.inf(f64), x);
    if (@abs(x) < 0x1p-60) return finish(.{ .m = sub(div(dd(1), dd(x)), euler), .k = 0 });
    if (x >= 0.5) return finish(gammaRight(dd(x)));
    if (x == @trunc(x)) return std.math.nan(f64);
    if (x < -190) {
        // |gamma(x)| < 2^-1100: the result is a signed zero.
        const odd = @mod(@trunc(x), 2) != 0;
        return if (odd) 0.0 else -0.0;
    }
    const n = @round(x);
    const f = x - n;
    var s = sinPi(f);
    if (@mod(n, 2) != 0) s = neg(s);
    const g = gammaRight(twoSum(1, -x));
    return finish(.{ .m = div(pi, mul(s, g.m)), .k = -g.k });
}

/// log gamma(x) for x >= 0.5 and x < 128, with no digit lost near the
/// roots at 1 and 2. `log(gamma(x))` in a double loses digits there: the
/// two values that cancel are both near 100 for a result near zero. The
/// double-double gamma keeps about 100 bits, so scaling it to a plain
/// double near 1 and taking the double-double log gives the result.
pub fn lgamma(x: f64) f64 {
    const r = gammaRight(dd(x));
    const g = scale(r.m, r.k);
    const l = logDD(if (g.hi < 0) neg(g) else g);
    return l.hi + l.lo;
}

test "gamma: correctly rounded values from 200-bit references (#2515)" {
    const cases = [_][2]f64{
        .{ 4.5, 0x1.74371e7866c65p+3 },
        .{ 0.1, 0x1.306ea7b280d87p+3 },
        .{ -2.5, -0x1.e3ff812e32183p-1 },
        .{ 170.5, 0x1.9589f849167a8p+1015 },
        .{ 1e-10, 0x1.2a05f1ffb61ddp+33 },
        .{ -171.3, 0x0.07b0983e6e0e0p-1022 },
    };
    for (cases) |c| try std.testing.expectEqual(c[1], gamma(c[0]));
    try std.testing.expect(std.math.isNan(gamma(-3)));
    try std.testing.expectEqual(std.math.inf(f64), gamma(172));
    try std.testing.expectEqual(-std.math.inf(f64), gamma(-1e-320));
}

test "gamma: the bits on 20,000 inputs are the same on each host (#2515)" {
    // The hash came from a native build, an x86-64 build with no fma,
    // and a wasm32-wasi build, which gave the same bits.
    const want: u64 = 0x31ebdc14d4346f04;
    var r = std.Random.DefaultPrng.init(2515);
    const rnd = r.random();
    var h: u64 = 0;
    for (0..20000) |i| {
        const x: f64 = switch (i % 4) {
            0 => rnd.float(f64) * 3,
            1 => rnd.float(f64) * 172,
            2 => -rnd.float(f64) * 190,
            else => (rnd.float(f64) * 2 - 1) * 1e-12,
        };
        const v = gamma(x);
        h = std.hash.Wyhash.hash(h, std.mem.asBytes(&@as(u64, @bitCast(v))));
    }
    try std.testing.expectEqual(want, h);
}
