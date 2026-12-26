//! Tests of encodings and the profiles of Tcl 9.1 on a channel.
//!
//! The rest of the channels is in channels_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");

test "the system encoding of a locale, as tclsh gives it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_]struct { env: []const [:0]const u8, want: []const u8 }{
        .{ .env = &.{"LANG=C"}, .want = "iso8859-1" },
        .{ .env = &.{}, .want = "iso8859-1" },
        .{ .env = &.{"LANG=en_US.UTF-8"}, .want = "utf-8" },
        .{ .env = &.{"LANG=de_DE.UTF-8@euro"}, .want = "iso8859-1" },
        .{ .env = &.{"LANG=C.utf8"}, .want = "utf-8" },
        .{ .env = &.{ "LANG=C", "LC_ALL=japanese" }, .want = "euc-jp" },
        .{ .env = &.{ "LC_ALL=", "LC_CTYPE=ru_RU", "LANG=C" }, .want = "iso8859-5" },
        .{ .env = &.{"LANG=fr_FR.ISO-8859-15"}, .want = "iso8859-15" },
        .{ .env = &.{"LANG=xx_YY.nosuch"}, .want = "iso8859-1" },
        .{ .env = &.{"LANG=xx.binary"}, .want = "iso8859-1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c.want, tcl.enc.fromEnvironment(&it, c.env));
}

test "a read of UTF-8 under a profile in 9.1: bytes that the end of the file cuts, surrogates, and C0 80 (#978)" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    _ = try it.eval(
        \\proc cps s {join [lmap c [split $s ""] {format %X [scan $c %c]}]}
        \\proc rd {bytes profile args} {
        \\    set o [open p978.bin wb]; puts -nonewline $o $bytes; close $o
        \\    set f [open p978.bin]
        \\    fconfigure $f -encoding utf-8 -profile $profile
        \\    set r [catch {read $f {*}$args} m]
        \\    close $f
        \\    file delete p978.bin
        \\    if {$r} { return ERR }
        \\    cps $m
        \\}
    );
    const cases = [_][2][]const u8{
        .{ "rd ab\\xe9 strict", "ERR" },
        .{ "rd ab\\xe9 replace", "61 62 FFFD" },
        .{ "rd ab\\xe2\\x82 replace", "61 62 FFFD FFFD" },
        .{ "rd ab\\xe2\\x82\\nc replace 3", "61 62 FFFD" },
        .{ "rd ab\\xe2\\x82\\nc strict 3", "ERR" },
        // A surrogate half and C0 80 are one character each.
        .{ "rd \\xed\\xa0\\x80a replace 2", "FFFD 61" },
        .{ "rd \\xc0\\x80a replace 2", "FFFD 61" },
        .{ "rd \\xed\\xa0\\x80\\xc0\\x80\\x82 tcl8", "D800 0 201A" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "Tcl 9 refuses a wide character in iso8859-1 with the default profile strict (io-15)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    // The default profile of Tcl 9 is strict, so a channel in iso8859-1
    // refuses a character above U+00FF also with no -profile. The
    // profiles replace and tcl8 write the question mark.
    try std.testing.expectEqualStrings("1 1 0 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding iso8859-1
        \\set a [catch {puts -nonewline $w \u2022}]
        \\fconfigure $w -profile strict
        \\set b [catch {puts -nonewline $w \u2022}]
        \\fconfigure $w -profile replace
        \\set c [catch {puts -nonewline $w \u2022}]
        \\fconfigure $w -profile tcl8
        \\set d [catch {puts -nonewline $w \u2022}]
        \\close $w; close $r
        \\set l [list $a $b $c $d]
    )));
}

test "Tcl 9 writes a wide character to a binary channel as a question mark (io-25)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    // A channel in binary translation keeps the encoding iso8859-1, so a
    // character above U+00FF writes the question mark, as in Tcl 9.1.
    try std.testing.expectEqualStrings("613f", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary -profile replace
        \\puts -nonewline $w a\u3042
        \\close $w
        \\fconfigure $r -translation binary
        \\binary encode hex [read $r]
    )));
}

test "Tcl 9 refuses a lone surrogate of a utf-8 channel, U+FFFD with replace (io-19)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    // The default profile strict fails the write.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding utf-8
        \\set a [catch {puts -nonewline $w a\ud800b}]
        \\close $w; close $r
        \\set a
    )));
    // replace writes U+FFFD, and a utf-16 channel keeps its bytes.
    try std.testing.expectEqualStrings("6162efbfbd", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding utf-8 -profile replace
        \\puts -nonewline $w ab\ud800
        \\close $w
        \\fconfigure $r -translation binary
        \\set h [binary encode hex [read $r]]
        \\close $r
        \\set h
    )));
    try std.testing.expectEqualStrings("6100fdff6200", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding utf-16le -profile replace
        \\puts -nonewline $w a\ud800b
        \\close $w
        \\fconfigure $r -translation binary
        \\set h [binary encode hex [read $r]]
        \\close $r
        \\set h
    )));
}

test "Tcl 9 refuses an odd byte and a lone surrogate of a utf-16 channel (io-20)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\puts -nonewline $w "a\0b"
        \\close $w
        \\fconfigure $r -encoding utf-16le
        \\set a [catch {read $r}]
        \\close $r
        \\lassign [chan pipe] r2 w2
        \\fconfigure $w2 -translation binary
        \\puts -nonewline $w2 "a\0\x3d\xd8"
        \\close $w2
        \\fconfigure $r2 -encoding utf-16le
        \\set b [catch {read $r2}]
        \\close $r2
        \\list $a $b
    )));
}

test "read with a count ends at a character that the input cuts (#2599)" {
    if (comptime !tcl.interp.chan_supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.channels));
        const r = try it.eval(
            \\set out {}
            \\foreach {enc one two} {
            \\    unicode "a\0b" "\0c\0"
            \\    unicode "a\0\x3d\xd8" "\x00\xdeb\0"
            \\    shiftjis "a\x82" "\xa0b"
            \\    iso2022-jp "a\x1b\x24" "B\x24\x22\x1b(B"
            \\} {
            \\    lassign [chan pipe] r w
            \\    fconfigure $r -blocking 0 -encoding $enc
            \\    fconfigure $w -translation binary -buffering none
            \\    puts -nonewline $w $one
            \\    set x [read $r 5]
            \\    lappend x [fblocked $r]
            \\    puts -nonewline $w $two
            \\    scan [read $r 5] %c c
            \\    lappend out $x [format %x $c]
            \\    close $r; close $w
            \\}
            \\set out
        );
        try std.testing.expectEqualStrings("{a 1} 62 {a 1} 1f600 {a 1} 3042 {a 1} 3042", try it.str(r));
    }
}

test "Tcl 9 reads a byte with no character in a table encoding as a strict error" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 ab", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -translation binary
        \\puts -nonewline $w ab\xc1; close $w
        \\fconfigure $r -encoding ascii -profile strict
        \\set c [catch {read $r} m o]
        \\close $r
        \\list $c [dict get $o -data]
    )));
}

test "Tcl 9 writes a character with no byte in a table encoding as a strict error" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval(
        \\lassign [chan pipe] r w
        \\fconfigure $w -encoding ascii -profile strict
        \\set a [catch {puts -nonewline $w \xc1}]
        \\fconfigure $w -profile tcl8
        \\set l [list $a [catch {puts -nonewline $w \xc1}]]
        \\close $w; close $r
        \\set l
    )));
}

test "encoding convertfrom utf-8: a lone byte 0x80..0x9F stays its own code point in Tcl 8.6" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    const script =
        \\set r {}
        \\foreach b {0x80 0x85 0x9e 0x9f 0xa0 0xff} {
        \\    lappend r [scan [encoding convertfrom utf-8 [binary format c $b]] %c]
        \\}
        \\join $r ,
    ;
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("128,133,158,159,160,255", try it.str(try it.eval(script)));
    // Tcl 9.1 stays as before: strict by default, and cp1252 with tcl8.
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("382", try it.str(try it.eval(
        \\scan [encoding convertfrom -profile tcl8 utf-8 [binary format c 0x9e]] %c
    )));
}

test "unicode tonfc names a bad option word as Tcl 9.1 does" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings(
        \\bad option "a": must be -profile|TCL LOOKUP INDEX option a|bad option "": must be -profile
    , try it.str(try it.eval(
        \\catch {unicode tonfc a b c} m o
        \\set r [list $m [dict get $o -errorcode]]
        \\catch {unicode tonfc {} b c} m
        \\join [lappend r $m] |
    )));
}

test "the encodings of Tcl 8.6 keep the C1 controls, 0x7F, and the bytes of cp864" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("128 81 3f 9f 3f 167", try it.str(try it.eval(
        \\proc cp s {scan $s %c}
        \\proc h s {binary scan $s H* x; set x}
        \\list [cp [encoding convertfrom utf-8 \x80]] [h [encoding convertto cp1250 \u0081]] [h [encoding convertto ascii \u007f]] [h [encoding convertto cp864 \u009f]] [h [encoding convertto cp864 \u20ac]] [cp [encoding convertfrom cp864 \xa7]]
    )));
}

test "an empty encoding name gives the error code TCL LOOKUP ENCODING with an empty element" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings(
        \\TCL LOOKUP ENCODING {}|unknown encoding ""
    , try it.str(try it.eval(
        \\catch {encoding convertto {} abc} m o
        \\join [list [dict get $o -errorcode] $m] |
    )));
}

test "source names a bad option word in the error code" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings(
        \\TCL LOOKUP INDEX option -badopt|bad option "-badopt": must be -encoding
    , try it.str(try it.eval(
        \\catch {source -badopt x nope.tcl} m o
        \\join [list [dict get $o -errorcode] $m] |
    )));
}

test "identity at 8.6 holds U+0000 as C0 80, as tclsh does" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("c080|00|c3a9|c080", try it.str(try it.eval(
        \\proc h s {binary scan $s H* x; set x}
        \\set nul [encoding convertfrom identity [binary format H* c080]]
        \\join [list [h [encoding convertto identity \x00]] [h [encoding convertto utf-8 \x00]] [h [encoding convertto identity \u00e9]] [h [encoding convertto identity $nul]]] |
    )));
}

test "tclsh 8.6 reads the free bytes of koi8-t and tis-620, and writes none" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 10_000_000;
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("136 ? 136 ? 136 \u{88}", try it.str(try it.eval(
        \\set r {}
        \\foreach e {koi8-t tis-620 cp874} {
        \\    lappend r [scan [encoding convertfrom $e \x88] %c] [encoding convertto $e \u0088]
        \\}
        \\join $r
    )));
}
