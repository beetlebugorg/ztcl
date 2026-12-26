//! Tests of `format`, `scan`, and `binary`, with the differences of Tcl
//! 8.6 and 9.1.
//!
//! The reading of integers is in numbers_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");

test "format: the fast %f gives the digits of the exact path" {
    const fmt_mod = @import("format.zig");
    var rng = std.Random.DefaultPrng.init(0x5eed);
    const r = rng.random();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [72]u8 = undefined;
    var fast: usize = 0;
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const prec = r.uintLessThan(usize, 10);
        // Values of each scale, and values on a grid of halves, where
        // the ties are.
        const x: f64 = switch (r.uintLessThan(u8, 4)) {
            0 => r.float(f64) * 100,
            1 => r.float(f64) * 1e12,
            2 => @as(f64, @floatFromInt(r.uintLessThan(u64, 1_000_000))) / std.math.pow(f64, 10, @floatFromInt(prec + 1)),
            else => @as(f64, @floatFromInt(r.uintLessThan(u64, 1_000_000))) / 8.0,
        };
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        const slow = try fmt_mod.formatFloat(a, x, 'f', prec, false);
        if (fmt_mod.fastFixed(&buf, x, prec)) |got| {
            fast += 1;
            std.testing.expectEqualStrings(slow, got) catch |e| {
                std.debug.print("x={e} prec={d}\n", .{ x, prec });
                return e;
            };
        }
    }
    // Most values take the fast path.
    try std.testing.expect(fast > 150_000);
}

test "binary scan has the field C in Tcl 9.1 only (TIP 586)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {list [binary scan "abc def \x00  " C* v] $v}
        \\    {list [binary scan "abc\x00ghiXY" C7a2 v w] $v $w}
        \\    {list [binary scan "abc" C v] $v}
        \\    {list [binary scan "\x00bc" C3 v] $v}
        \\    {list [binary scan "ab" C3 v]}
        \\    {binary format C abc}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const bad = "bad field specifier \"C\"";
    const old = bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad ++ "|" ++ bad;
    const new = "1 {abc def }|2 abc XY|1 a|1 {}|0|" ++ bad;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ old, new }) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "binary scan checks the characters of one long string one time in Tcl 9.1" {
    const more = @import("more.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // zlib and binary format keep the low byte of a character. The byte
    // form that they leave does not hide the error of binary scan.
    try std.testing.expectEqualStrings(
        "300 1 {expected code point values below 0xff but value at byte offset 299 was 0x100} 1 233",
        try it.str(try it.eval(
            \\set wide [string repeat \u00e9 299]\u0100
            \\set r [string length [binary format a* $wide]]
            \\lappend r [catch {binary scan $wide cu v} m] $m
            \\set s [string repeat \u00e9 300]
            \\lappend r [binary scan $s @299cu v] $v
        )),
    );
    // Another check of the characters finds the character above U+00FF.
    // The second call reads only the entry, so it does not find it.
    const s = try it.str(try it.eval("set wide"));
    const fresh: tcl.Value = .{ .str = s };
    try std.testing.expectError(error.TclError, more.bytesStrict(&it, fresh));
    it.heap.bytes_of = @splat(.{});
    it.heap.putBytes(s, "abc", false);
    try std.testing.expectEqualStrings("abc", try more.bytesStrict(&it, fresh));
}

test "format %llu is an error in Tcl 8.6, and wide values keep 64 bits (#1691)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    const script =
        \\set r {}
        \\foreach s {
        \\    {format %d 2147483648} {format %d -2147483649} {format %x 4294967296}
        \\    {format %u -1} {format %o 4294967296} {format %llu 5} {format %llx 4294967296}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    try std.testing.expectEqualStrings(
        "2147483648|-2147483649|100000000|18446744073709551615|40000000000|unsigned bignum format is invalid|100000000",
        try it.str(try it.eval(script)),
    );
}

test "format and scan keep 32 bits with no size in Tcl 9.1 only (TIP 697)" {
    const script =
        \\set r {}
        \\foreach s {
        \\    {format {%x %d %u %o} -1 7810179016327718216 -1 -1}
        \\    {format {%lx %ld %llx %Ld %hx} -1 7810179016327718216 -1 100000000000000000000 -1}
        \\    {format {%08x %#x %5d} 0xaaaaaaaaab -1 4294967297}
        \\    {format {%zd %td %jd %qd} 8589934592 8589934592 8589934592 8589934592}
        \\    {scan {ffffffffffffffff 4294967280 4294967280 -1} {%x %d %u %u}}
        \\    {scan {20000000000000000000 20000000000000000000 20000000000000000000 20000000000000000000} {%d %ld %lld %Ld}}
        \\    {scan {-5 -5000000000 8589934592 12} {%d %d %ld %hd}}
        \\    {scan {42 43 44 8589934592} {%jd %qd %zd %td}}
        \\    {scan 207698809136909011942886895 %llu}
        \\    {scan -207698809136909011942886895 %llu}
        \\} {
        \\    catch $s m
        \\    lappend r $m
        \\}
        \\join $r |
    ;
    const want = [_][]const u8{
        "ffffffffffffffff 7810179016327718216 18446744073709551615 1777777777777777777777|bad field specifier \"L\"|aaaaaaaaab 0xffffffffffffffff 4294967297|bad field specifier \"z\"|-1 4294967280 4294967280 18446744073709551615|9223372036854775807 9223372036854775807 20000000000000000000 9223372036854775807|-5 -5000000000 8589934592 12|bad scan conversion character \"j\"|unsigned bignum scans are invalid|unsigned bignum scans are invalid",
        "ffffffff 1819043144 4294967295 37777777777|ffffffffffffffff 7810179016327718216 -1 100000000000000000000 ffff|aaaaaaab 0xffffffff     1|8589934592 8589934592 8589934592 8589934592|-1 -16 18446744073709551600 18446744073709551615|2147483647 9223372036854775807 20000000000000000000 20000000000000000000|-5 -2147483648 8589934592 12|42 43 44 8589934592|207698809136909011942886895|unsigned bignum scans are invalid",
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, want) |v, w| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(w, try it.str(try it.eval(script)));
    }
}

test "format: an integer above 64 bits in base 8, and the prefix of the alternate form" {
    const script = "list [format %llo 18446744073709551616] [format %llo 123456789012345678901234567890] [format %#llx -18446744073709551617] [format %#llo -5] [format %#o 8] [format %#X 255] [format %#x 0] [catch {format %Ld 5}]";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "2000000000000000000000 143564417755415637016711617605322 -0x10000000000000001 -05 010 0XFF 0x0 1",
        "2000000000000000000000 143564417755415637016711617605322 -0x10000000000000001 -0o5 0o10 0xFF 0 0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: %e and %g round by the exact value of the double (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {
        \\    %g 4682.125 %.3g 52.55 %.2e 1.125 %.0e 25 %.1e 0.125 %.1e 2.25 %.3g 5.425 %.4g 259.25
        \\    %.2e 518.5 %.2e 519.5 %.0e 35 %.1g 0.95 %.3E 9.9995 %.4g 99995 %.2g 99.5 %#.3g 2.0
        \\    %.14g 0.1 %.15g 1e23 %.17g 0.1 %.3g 5e-324 %#.0e 25 %#.0f 2.5 %.1f 0.25 %.0f 0.5 %g 0
        \\} {
        \\    lappend r [format $f $x]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "4682.12 52.5 1.12e+00 2e+01 1.2e-01 2.2e+00 5.42 259.2 5.18e+02 5.20e+02 4e+01 0.9 9.999E+00 1e+05 1e+02 2.00 0.1 1e+23 0.10000000000000001 4.94e-324 2.e+01 2. 0.2 0 0",
        "4682.12 52.5 1.12e+00 2e+01 1.2e-01 2.2e+00 5.42 259.2 5.18e+02 5.20e+02 4e+01 0.9 9.999E+00 1e+05 1e+02 2.00 0.1 1e+23 0.10000000000000001 4.94e-324 2.e+01 2. 0.2 0 0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a precision above 300 digits (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {%.400f 1.0 %.1200f 5e-324 %.1200e 1.5 %#.1200g 2.5 %.1200g 0.1 %.5000f 1e300 %.2000000d 1 %.0f 1e300 %.1200s ab %1300.1200f| -1} {
        \\    set s [format $f $x]
        \\    lappend r [string length $s],[string length [string trimright $s 0]],[string range $s end-3 end]
        \\}
        \\lappend r [string range [format %.330f 5e-324] end-7 end]
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "402,2,0000 1202,1076,0000 1206,1204,e+00 1201,3,0000 57,57,5625 5302,302,0000 2000000,2000000,0001 301,300,0160 2,2,ab 1301,1301,000| 04940656",
        "402,2,0000 1202,1076,0000 1206,1204,e+00 1201,3,0000 57,57,5625 5302,302,0000 2000000,2000000,0001 301,300,0160 2,2,ab 1301,1301,000| 04940656",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a large width or precision stops at the limits (#2599)" {
    for ([_][]const u8{ "%.2000000000f", "%.2000000000d", "%.2000000000e", "%#.2000000000g", "%2000000000s" }) |f| {
        var buf: [64]u8 = undefined;
        // Above the most characters of a value.
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        it.gc.on = false;
        it.mem_limit = 8 << 20;
        try std.testing.expectError(error.TclError, it.eval(try std.fmt.bufPrint(&buf, "format {s} 1", .{f})));
        try std.testing.expectEqualStrings("max size for a Tcl value exceeded", try it.str(it.result));
        // A count of more than 32 bits, in the format and in a `*`: a
        // `usize` of a 32-bit target does not hold it.
        const at = std.mem.indexOf(u8, f, "2000000000").?;
        for ([_][2][]const u8{ .{ "99999999999", "" }, .{ "4294967296", "" }, .{ "*", "4294967296" } }) |c| {
            const big = try std.fmt.bufPrint(&buf, "format {s}{s}{s} {s} 1", .{ f[0..at], c[0], f[at + 10 ..], c[1] });
            try std.testing.expectError(error.TclError, it.eval(big));
            try std.testing.expectEqualStrings("max size for a Tcl value exceeded", try it.str(it.result));
        }
        // One digit less stops at the memory limit, before the allocation.
        const script = try std.fmt.bufPrint(&buf, "format {s}200000000{s} 1", .{ f[0..at], f[at + 10 ..] });
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
        try std.testing.expect(it.counter.mem_peak <= 2 * it.mem_limit);
        // Each 4,096 bytes of padding use a compute unit.
        it.compute_limit = 1000;
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
        it.compute_limit = 1000;
        _ = try it.eval("format {%.2000000s %.2000000g} a 1.5");
    }
}

test "format: the sign flags and the prefix with the size ll (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%+llx {% llo} %+llb %+#llX %#llo {%+ #llx} %#llx %+08llx %#lld %+lld {% #.4lld} %+llu %#llu {% #010llu} %+x %#u} {
        \\    foreach v {65536 0 -5 99999999999999999999 -99999999999999999999} {
        \\        if {[catch {format $f| $v} m]} {set m $v:[string index $m 0]}
        \\        lappend r $m
        \\    }
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "+10000| +0| -5| +56bc75e2d630fffff| -56bc75e2d630fffff|  200000|  0| -5|  12657072742654303777777| -12657072742654303777777| +10000000000000000| +0| -101| +1010110101111000111010111100010110101100011000011111111111111111111| -1010110101111000111010111100010110101100011000011111111111111111111| +0X10000| +0X0| -0X5| +0X56BC75E2D630FFFFF| -0X56BC75E2D630FFFFF| 0200000| 0| -05| 012657072742654303777777| -012657072742654303777777| +0x10000| +0x0| -0x5| +0x56bc75e2d630fffff| -0x56bc75e2d630fffff| 0x10000| 0x0| -0x5| 0x56bc75e2d630fffff| -0x56bc75e2d630fffff| +0010000| +0000000| -0000005| +56bc75e2d630fffff| -56bc75e2d630fffff| 65536| 0| -5| 99999999999999999999| -99999999999999999999| +65536| +0| -5| +99999999999999999999| -99999999999999999999|  65536|  0000| -0005|  99999999999999999999| -99999999999999999999| 65536:u 0:u -5:u 99999999999999999999:u -99999999999999999999:u 65536:u 0:u -5:u 99999999999999999999:u -99999999999999999999:u 65536:u 0:u -5:u 99999999999999999999:u -99999999999999999999:u 10000| 0| fffffffffffffffb| 6bc75e2d630fffff| 9438a1d29cf00001| 65536| 0| 18446744073709551611| 7766279631452241919| 10680464442257309697|",
        "+10000| +0| -5| +56bc75e2d630fffff| -56bc75e2d630fffff|  200000|  0| -5|  12657072742654303777777| -12657072742654303777777| +10000000000000000| +0| -101| +1010110101111000111010111100010110101100011000011111111111111111111| -1010110101111000111010111100010110101100011000011111111111111111111| +0x10000| +0| -0x5| +0x56BC75E2D630FFFFF| -0x56BC75E2D630FFFFF| 0o200000| 0| -0o5| 0o12657072742654303777777| -0o12657072742654303777777| +0x10000| +0| -0x5| +0x56bc75e2d630fffff| -0x56bc75e2d630fffff| 0x10000| 0| -0x5| 0x56bc75e2d630fffff| -0x56bc75e2d630fffff| +0010000| +0000000| -0000005| +56bc75e2d630fffff| -56bc75e2d630fffff| 0d65536| 0| -0d5| 0d99999999999999999999| -0d99999999999999999999| +65536| +0| -5| +99999999999999999999| -99999999999999999999|  0d65536|  0000| -0d0005|  0d99999999999999999999| -0d99999999999999999999| +65536| +0| -5:u +99999999999999999999| -99999999999999999999:u 0d65536| 0| -5:u 0d99999999999999999999| -99999999999999999999:u  0d0065536|  000000000| -5:u  0d99999999999999999999| -99999999999999999999:u 10000| 0| fffffffb| 630fffff| 9cf00001| 65536| 0| 4294967291| 1661992959| 2632974337|",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: the flag 0 with the flag - (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%-05s %05s %0-8.3s %-05c %-05d %-05.3d %-#08x %-05lld %-+05d %-05.1f %-010e %-05g %-0*s} {
        \\    lappend r [format $f| {*}[expr {$f eq {%-0*s} ? "-4 65" : "65"}]]
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "65000| 00065| 65000000| A0000| 00065| 065  | 0x000041| 00065| +0065| 65.0 | 6.500000e+01| 65   | 6500|",
        "65000| 00065| 65000000| A0000| 00065| 065  | 0x000041| 00065| +0065| 65.0 | 6.500000e+01| 65   | 6500|",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: the 0 of %#o is a digit of the precision in Tcl 8.6 (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%#.5o %#.3o %#.2o %#.0o %#5o %#05o %#.5llo %#ho} {
        \\    foreach v {31 0 -8} {lappend r [format $f $v]}
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "00037 00000 01777777777777777777770 037 000 01777777777777777777770 037 00 01777777777777777777770 037 0 01777777777777777777770   037     0 01777777777777777777770 00037 00000 01777777777777777777770 00037 00000 -00010 037 0 0177770",
        "0o00037 00000 0o37777777770 0o037 000 0o37777777770 0o37 00 0o37777777770 0o37 0 0o37777777770  0o37     0 0o37777777770 0o037 00000 0o37777777770 0o00037 00000 -0o00010 0o37 0 0o177770",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: %p has the prefix 0x for the value 0 (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%p %+p %10p %-10p| %010p %.5p %.0p %lp} {
        \\    foreach v {0 255 -1} {lappend r [catch {format $f $v} m]:$m}
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\" 1:bad field specifier \"p\"",
        "0:0x0 0:0xff 0:0xffffffffffffffff 0:0x0 0:0xff 0:0xffffffffffffffff 0:       0x0 0:      0xff 0:0xffffffffffffffff 0:0x0       | 0:0xff      | 0:0xffffffffffffffff| 0:0x00000000 0:0x000000ff 0:0xffffffffffffffff 0:0x00000 0:0x000ff 0:0xffffffffffffffff 0:0x0 0:0xff 0:0xffffffffffffffff 0:0x0 0:0xff 0:0xffffffffffffffff",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: more than one size is an error (#2599)" {
    const script =
        \\set r {}
        \\foreach f {%hhd %hld %lhd %llld %LLd %lLd %jjd %zld %llhd %ld %lld %hd %hs %lc %llf} {
        \\    lappend r [catch {format $f 65} m] $m
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"L\" 1 bad field specifier \"L\" 1 bad field specifier \"j\" 1 bad field specifier \"z\" 1 bad field specifier \"h\" 0 65 0 65 0 65 0 65 0 A 0 65.000000",
        "1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"h\" 1 bad field specifier \"l\" 1 bad field specifier \"L\" 1 bad field specifier \"L\" 1 bad field specifier \"j\" 1 bad field specifier \"l\" 1 bad field specifier \"h\" 0 65 0 65 0 65 0 65 0 A 0 65.000000",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: %a, %A, and the sizes I, I32, and I64 of Tcl 9.1 (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {
        \\    %a 1.0 %a -0.0 %a 0.1 %a 7 %a 5e-324 %a 1e-310 %a 1.7976931348623157e308 %A 0.1 %a Inf
        \\    %.0a 1.5 %.0a 2.75 %.1a 1.96875 %.1a 1.15625 %.1a 1.09375 %.3a 1e-310 %.20a 0.1 %#.0a 1 %#a 0
        \\    %+a 1.5 {% a} 1.5 %020a -2.75 %-12a| 1.5 %12.2a| 1.5 %la 65
        \\    %Id 5000000000 %I32d 5000000000 %I64d 5000000000 %I64x -1 %Ix -1 %I32p 5000000000
        \\    %I33d 1 %I32ld 1 %hId 1 %I 1
        \\} {
        \\    catch {format $f $x} m
        \\    lappend r $m
        \\}
        \\catch {format %.2000a 1.5} m
        \\lappend r [string length $m] [string range $m end-5 end]
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"A\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"a\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" bad field specifier \"I\" 23 er \"a\"",
        "0x1p+0 -0x0p+0 0x1.999999999999ap-4 0x1.cp+2 0x0.0000000000001p-1022 0x0.012688b70e62bp-1022 0x1.fffffffffffffp+1023 0x1.999999999999Ap-4 inf 0x2p+0 0x1p+1 0x2.0p+0 0x1.2p+0 0x1.2p+0 0x0.012p-1022 0x1.999999999999a0000000p-4 0x1.p+0 0x0.p+0 +0x1.8p+0  0x1.8p+0 -0x000000000001.6p+1 0x1.8p+0    |    0x1.80p+0| 0x1.04p+6 705032704 705032704 5000000000 ffffffffffffffff ffffffff 0x12a05f200 bad field specifier \"3\" bad field specifier \"l\" bad field specifier \"I\" format string ended in middle of field specifier 2007 000p+0",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a NaN is an error of a float conversion (#2599)" {
    const script =
        \\set r {}
        \\foreach {f x} {%f NaN %e -NaN %010.3G nan %g NaN(123) %s NaN %f Inf %05G -inf} {
        \\    lappend r [catch {format $f $x} m o] $m [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : ""}]
        \\}
        \\join $r |
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|0|NaN||0|inf||0| -INF|",
        "1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|1|floating point value is Not a Number|TCL VALUE DOUBLE NAN|0|NaN||0|inf||0| -INF|",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a message of a bad number cuts the value to 50 bytes in Tcl 8.6" {
    const script =
        \\set out {}
        \\foreach v [list [string repeat a 60] [string repeat \u00e9 60] [string repeat \u4e2d 60]] {
        \\    catch {format %d $v} m
        \\    lappend out [string bytelength [string range $m 26 end-1]]
        \\}
        \\catch {binary format i [string repeat a 60]} m
        \\lappend out [string bytelength [string range $m 26 end-1]]
        \\join $out ,
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("50,50,48,50", try it.str(try it.eval(script)));
}

test "format: a %c, a width, and a precision outside 32 bits (#2599)" {
    const script =
        \\set r {}
        \\foreach v {65 4294967361 4294967296 -4294967295 -2147483649 99999999999999999999 1114112} {
        \\    lappend r [catch {format %c $v} m] [expr {[string length $m] == 1 ? [scan $m %c] : $m}]
        \\}
        \\foreach {f v} {%-*d 99999999999999999999 %*d x} {
        \\    lappend r [catch {format $f $v 5} m] $m
        \\}
        \\join $r |
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "0|65|1|integer value too large to represent|1|integer value too large to represent|0|1|0|65533|1|integer value too large to represent|0|65533|1|integer value too large to represent|1|expected integer but got \"x\"",
        "0|65|1|integer value too large to represent|1|integer value too large to represent|1|integer value too large to represent|1|integer value too large to represent|1|integer value too large to represent|0|65533|1|integer value too large to represent|1|expected integer but got \"x\"",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: the order and the codes of the errors (#2599)" {
    const script =
        \\set r {}
        \\foreach c {
        \\{%} {%d} {%s%s a} {%1$s-%s a b} {%s-%1$s a b} {%3$s a b} {%0$s a} {%y 1} {%y} {%l 1} {%5} {%1$*d 5} {%1$.*d 5}
        \\{%*y 5} {%*d x} {%.*d x} {%1$*d x} {%.*d 5} {{%2$s %1$} a b} {%1$s% a} {%5% 1} {{%1$s %%} a} {%éx 1} {%5.-3d 3} {%$d 1} {%1$*2$s 4 a} {%99999999999d}
        \\{%99999999999999999999$s a} {%99999999999999999999s a} {%lld x} 
        \\} {
        \\    lappend r $c [catch {format {*}$c} m o] $m [expr {[dict exists $o -errorcode] ? [dict get $o -errorcode] : ""}]
        \\}
        \\lappend r [catch {format %llu x} m] [expr {$tcl_version < 9 ? $m eq "unsigned bignum format is invalid" : $m eq {expected integer but got "x"}}]
        \\join $r "\n"
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "%\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%s%s a\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$s-%s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%s-%1$s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%3$s a b\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%0$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%y 1\n1\nbad field specifier \"y\"\nTCL FORMAT BADTYPE\n%y\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%l 1\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%1$.*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%*y 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%.*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d x\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%.*d 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n{%2$s %1$} a b\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%1$s% a\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%5% 1\n1\nbad field specifier \"%\"\nTCL FORMAT BADTYPE\n{%1$s %%} a\n0\na %\n\n%éx 1\n1\nbad field specifier \"é\"\nTCL FORMAT BADTYPE\n%5.-3d 3\n1\nbad field specifier \"-\"\nTCL FORMAT BADTYPE\n%$d 1\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%1$*2$s 4 a\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%99999999999d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%99999999999999999999$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%99999999999999999999s a\n1\nmax size for a Tcl value exceeded\nTCL FORMAT OVERFLOW\n%lld x\n1\nexpected integer but got \"x\"\nTCL VALUE NUMBER\n1\n1",
        "%\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%s%s a\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$s-%s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%s-%1$s a b\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%3$s a b\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%0$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%y 1\n1\nbad field specifier \"y\"\nTCL FORMAT BADTYPE\n%y\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%l 1\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%1$.*d 5\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%*y 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%.*d x\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%1$*d x\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%.*d 5\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n{%2$s %1$} a b\n1\nformat string ended in middle of field specifier\nTCL FORMAT INCOMPLETE\n%1$s% a\n1\ncannot mix \"%\" and \"%n$\" conversion specifiers\nTCL FORMAT MIXEDSPECTYPES\n%5% 1\n1\nbad field specifier \"%\"\nTCL FORMAT BADTYPE\n{%1$s %%} a\n0\na %\n\n%éx 1\n1\nbad field specifier \"é\"\nTCL FORMAT BADTYPE\n%5.-3d 3\n1\nbad field specifier \"-\"\nTCL FORMAT BADTYPE\n%$d 1\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%1$*2$s 4 a\n1\nbad field specifier \"$\"\nTCL FORMAT BADTYPE\n%99999999999d\n1\nnot enough arguments for all format specifiers\nTCL FORMAT FIELDVARMISMATCH\n%99999999999999999999$s a\n1\n\"%n$\" argument index out of range\nTCL FORMAT INDEXRANGE\n%99999999999999999999s a\n1\nmax size for a Tcl value exceeded\nTCL FORMAT OVERFLOW\n%lld x\n1\nexpected integer but got \"x\"\nTCL VALUE NUMBER\n1\n1",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: a large hexadecimal integer in a float conversion (#2599)" {
    const script =
        \\list [format %f 0xFFFFFFFFFFFFFFFFFF] [format %.3e -0b[string repeat 1 70]] [format %g 0x1F] [format %.1f 99999999999999999999] [catch {format %f 0x} m] $m
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "4722366482869645213696.000000 -1.181e+21 31 100000000000000000000.0 1 {expected floating-point number but got \"0x\"}",
        "4722366482869645213696.000000 -1.181e+21 31 100000000000000000000.0 1 {expected floating-point number but got \"0x\"}",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "format: digits after a width of * have no effect (#2599)" {
    const script =
        \\list [format %*5d| 3 7] [format %-*12s| 3 a] [catch {format %.*5d 3 7} m] $m
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "{  7|} {a  |} 1 {bad field specifier \"5\"}",
        "{  7|} {a  |} 1 {bad field specifier \"5\"}",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "binary gives the results and the error codes of tclsh 8.6 and 9.1 (ztcl#979)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |ver| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(ver);
        const got = try it.str(try it.eval(
            \\proc t {s} {
            \\    set r [catch $s m o]
            \\    if {!$r} {binary scan $m H* m; return $m}
            \\    list $m [dict get $o -errorcode]
            \\}
            \\binary scan [binary format w -2] wu a
            \\list [t {binary format x*}] [t {binary format w 99999999999999999999}] $a \
            \\    [t {binary decode uuencode bogus!}] [t {binary decode uuencode -strict #D5J}] \
            \\    [t {binary decode hex}] [t {binary format f x}] [t {binary encode base64 -maxlen -1 x}]
        ));
        const want = if (ver == .v8_6)
            \\{{cannot use "*" in format string with "x"} NONE} {{integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}} 18446744073709551614 {{invalid uuencode character "b" at position 0} {TCL BINARY DECODE INVALID}} 915aa0 {{wrong # args: should be "binary decode hex ?options? data"} {TCL WRONGARGS}} {{expected floating-point number but got "x"} {TCL VALUE NUMBER}} {{line length out of range} {TCL BINARY ENCODE LINE_LENGTH}}
        else
            \\{{cannot use "*" in format string with "x"} NONE} ffff0f632d5ec76b 18446744073709551614 {{invalid uuencode character "b" (U+000062) at position 0} {TCL BINARY DECODE INVALID}} 915aa0 {{wrong # args: should be "binary decode hex ?options? data"} {TCL WRONGARGS}} {{expected floating-point number but got "x"} {TCL VALUE NUMBER}} {{line length out of range} {TCL BINARY ENCODE LINE_LENGTH}}
        ;
        try std.testing.expectEqualStrings(want, got);
    }
}
