//! Tests of `tcl::unsupported::clock::configure` and
//! `::tcl::clock::DataDir` of Tcl 9.1 (clock.zig, ztcl#2370).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;
const ev = @import("testkit.zig").eval;

test "clock configure exists in Tcl 9.1 only and sets the rules of a scan" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try t.expectEqualStrings("0 0", try ev(&it, "list [llength [info commands tcl::unsupported::clock::*]] [info exists ::tcl::clock::DataDir]"));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("1 1", try ev(&it, "list [llength [info commands tcl::unsupported::clock::*]] [info exists ::tcl::clock::DataDir]"));
    // The defaults, and a prefix of an option.
    try t.expectEqualStrings("1 -2147483648 2147483647 2000 38 {}", try ev(&it,
        \\set c tcl::unsupported::clock::configure
        \\list [$c -valid] [$c -min-year] [$c -max-year] [$c -year-century] [$c -century-switch] [$c]
    ));
    // A year outside the range, and the century of a year of two digits.
    try t.expectEqualStrings("1 {unable to convert input string: invalid year} 1949 1951", try ev(&it,
        \\$c -max-year 2100
        \\set r [list [catch {clock scan 2200-01-01 -format %Y-%m-%d -base 0 -gmt 1} m] $m]
        \\$c -max-year 2147483647 -century-switch 50 -year-century 1900
        \\lappend r [clock format [clock scan 49-01-01 -format %y-%m-%d -base 0 -gmt 1] -format %Y -gmt 1]
        \\$c -century-switch 38 -year-century 2000
        \\lappend r [clock format [clock scan 51-01-01 -format %y-%m-%d -base 0 -gmt 1] -format %Y -gmt 1]
    ));
    // -validate 0 is the default of clock scan: a day 31 of February
    // moves on.
    try t.expectEqualStrings("0 1", try ev(&it,
        \\set r [$c -validate 0]
        \\lappend r [expr {![catch {clock scan 2001-02-31 -format %Y-%m-%d -base 0 -gmt 1}]}]
    ));
    try t.expectEqualStrings("{bad option \"-x\": must be -default-locale, -clear, -current-locale, -year-century, -century-switch, -min-year, -max-year, -max-jdn, -validate, -setup-tz, or -system-tz} {CLOCK badOption -x}", try ev(&it,
        \\catch {$c -x} m o
        \\list $m [dict get $o -errorcode]
    ));
    try it.setTclVersion(.v8_6);
    try t.expectEqualStrings("0", try ev(&it, "llength [info commands tcl::unsupported::clock::*]"));
}

/// A clock that moves 10 µs at each read, so each run of `timerate`
/// takes 10 µs.
const Tick = struct {
    var us: i64 = 0;
    fn now(_: ?*anyopaque) i64 {
        us += 10;
        return us;
    }
};

test "timerate takes a time from 2^63 to 2^64-1 as a negative one in Tcl 8.6 (#2599)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "0 1", "1 IOVERFLOW" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.clock));
        it.hosts.clock = .{ .now = Tick.now };
        try it.setTclVersion(v);
        try t.expectEqualStrings(want, try ev(&it,
            \\set c [catch {timerate {} 18446744073709551615} m o]
            \\list $c [expr {$c ? [lindex [dict get $o -errorcode] 1] : [lindex $m 2]}]
        ));
    }
}

test "timerate -calibrate keeps the overhead for the next timerate" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.hosts.clock = .{ .now = Tick.now };
    // Each run reads the clock once: 10 µs, and the last read 10 more.
    try t.expectEqualStrings("12.5 µs/#-overhead 12.500000 µs/# 4 # 80000 #/sec", try ev(&it, "timerate -calibrate {} 1000 4"));
    try t.expectEqualStrings("0.000000 µs/# 4 # 1000000.000 #/sec 0.000 net-ms", try ev(&it, "timerate {} 1000 4"));
    try t.expectEqualStrings("12.500000 µs/# 4 # 80000.000 #/sec 0.050 net-ms", try ev(&it, "timerate -overhead 0 {} 1000 4"));
    // One slow run does not end the measure before MAXCOUNT.
    try t.expectEqualStrings("6", try ev(&it, "set n 0; lindex [timerate -overhead 0 {if {[incr n] == 2} {clock microseconds; clock microseconds; clock microseconds}} 1000 6] 2"));
}

test "clock of Tcl 9.1: now, bad seconds, an option twice, and an unsafe zone" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("{bad seconds \"foo\": must be now or integer} {CLOCK badOption foo}", try ev(&it, "catch {clock format foo} m o; list $m [dict get $o -errorcode]"));
    try t.expectEqualStrings("{bad option \"-gmt\": doubly present} {CLOCK badOption -gmt}", try ev(&it, "catch {clock format 0 -gmt 1 -gmt 0} m o; list $m [dict get $o -errorcode]"));
    try t.expectEqualStrings("{time zone \":../X\" not valid} {CLOCK badTimeZone :../X}", try ev(&it, "catch {clock format 0 -timezone ../X} m o; list $m [dict get $o -errorcode]"));
    // A POSIX rule with colons stays a zone.
    try t.expectEqualStrings("2004-04-05 01:59:59 -0400", try ev(&it, "clock format 1081144799 -format {%Y-%m-%d %H:%M:%S %z} -timezone EST05:00EDT04:00,M4.1.0/02:00,M10.5.0/02:00"));
}

test "clock of Tcl 9.1: %EJ, %Ej, and a stardate scan that rounds the day" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("2440588.5 2440588", try ev(&it, "clock format 43200 -format {%EJ %J} -gmt 1"));
    try t.expectEqualStrings("1482857280", try ev(&it, "clock scan {Stardate 70986.7} -format %Q -gmt 1 -base 0"));
    try t.expectEqualStrings("1482861600", try ev(&it, "clock scan {Stardate 70986.75} -format %Q -gmt 1 -base 0"));
}

test "clock scan of Tcl 9.1: a day of the year against a month and a day" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("{unable to convert input string: ambiguous day} {CLOCK invInpStr day}", try ev(&it, "catch {clock scan 19700101002 -format %Y%m%d%j -gmt 1 -base 0} m o; list $m [dict get $o -errorcode]"));
    try t.expectEqualStrings("86400", try ev(&it, "clock scan 19700102002 -format %Y%m%d%j -gmt 1 -base 0"));
    try t.expectEqualStrings("0", try ev(&it, "clock scan 19700101002 -format %Y%m%d%j -gmt 1 -base 0 -validate 0"));
}

test "clock scan of Tcl 9.1: a numeric field leaves digits for the next fields" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("2001-01-01", try ev(&it, "clock format [clock scan 111 -format %d%m%y -gmt 1 -base 0] -format %Y-%m-%d -gmt 1"));
    try t.expectEqualStrings("2001-01-11", try ev(&it, "clock format [clock scan {111 1} -format %d%m%y -gmt 1 -base 0] -format %Y-%m-%d -gmt 1"));
    try t.expectEqualStrings("2011-01-02 13:12:00", try ev(&it, "clock format [clock scan {1112 13120} -format {%y%m%d %H%M%S} -gmt 1 -base 0] -format {%Y-%m-%d %T} -gmt 1"));
}

test "clock scan of Tcl 9.1: a Julian day wins over the other fields in any order" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("0 0", try ev(&it, "list [clock scan {2440588 000101} -format {%J %y%m%d} -gmt 1 -base 0] [clock scan {000101 2440588} -format {%y%m%d %J} -gmt 1 -base 0]"));
    try t.expectEqualStrings("0 0", try ev(&it, "list [clock scan {1970W014 0201} -format {%GW%V%u %m%d} -gmt 1 -base 0] [clock scan {0201 1970W014} -format {%m%d %GW%V%u} -gmt 1 -base 0]"));
    try t.expectEqualStrings("unable to convert input string: invalid day of week", try ev(&it, "catch {clock scan {0 1} -format {%s %u} -gmt 1 -base 0} m; set m"));
}

test "clock: a POSIX zone with day-of-year rules" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try t.expectEqualStrings("{2030-01-07 19:00:00 -0500 EST} {2030-07-08 08:00:00 -0400 EDT}", try ev(&it, "list [clock format 1894060800 -timezone EST5EDT,J60,J300 -format {%Y-%m-%d %T %z %Z}] [clock format 1909742400 -timezone EST5EDT,J60,J300 -format {%Y-%m-%d %T %z %Z}]"));
    try t.expectEqualStrings("2030-07-08 16:30:00 +0430 IRDT", try ev(&it, "clock format 1909742400 -timezone IRST-3:30IRDT,J79/24,J263/24 -format {%Y-%m-%d %T %z %Z}"));
    try t.expectEqualStrings("-0400", try ev(&it, "clock format 1909742400 -timezone EST5EDT,59,299 -format %z"));
}

test "clock of Tcl 9.1: the range errors and the code of a free-form error" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("{integer value too large to represent} {CLOCK badOption 0x00F0000000000001}", try ev(&it, "catch {clock format 0x00F0000000000001 -gmt 1} m o; list $m [dict get $o -errorcode]"));
    try t.expectEqualStrings("{CLOCK badOption 0x8000000000000000}", try ev(&it, "catch {clock format 0x8000000000000000 -gmt 1} m o; list [dict get $o -errorcode]"));
    try t.expectEqualStrings("{CLOCK dateTooLarge}", try ev(&it, "catch {clock scan 99999999999999999999 -format %s -gmt 1 -base 0} m o; list [dict get $o -errorcode]"));
    try t.expectEqualStrings("{requested date too large to represent} {CLOCK dateTooLarge}", try ev(&it, "catch {clock scan 5373485 -format %J -gmt 1 -base 0} m o; list $m [dict get $o -errorcode]"));
    try t.expectEqualStrings("{TCL VALUE DATE PARSE}", try ev(&it, "catch {clock scan {bogus words} -gmt 1 -base 0} m o; list [dict get $o -errorcode]"));
}

test "clock scan of Tcl 9.1: %EJ and %Ej with a fraction of the day" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("0 43200 43200 86400", try ev(&it, "list [clock scan 2440588 -format %EJ -gmt 1 -base 0] [clock scan 2440588 -format %Ej -gmt 1 -base 0] [clock scan 2440588.5 -format %EJ -gmt 1 -base 0] [clock scan 2440588.5 -format %Ej -gmt 1 -base 0]"));
    try t.expectEqualStrings("0", try ev(&it, "clock scan {2440588.0 20000101 010203} -format {%EJ %Y%m%d %H%M%S} -gmt 1 -base 0"));
}

test "clock scan of Tcl 9.1: a zone with an offset right after it" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("99964000 99964000 99960400 100015200", try ev(&it, "list [clock scan GMT+1000 -base 100000000 -gmt 1] [clock scan GMT+10 -base 100000000 -gmt 1] [clock scan CET+1000 -base 100000000 -gmt 1] [clock scan {00:00 GMT+1000 +1 day} -base 100000000 -gmt 1]"));
    try it.setTclVersion(.v8_6);
    try t.expectEqualStrings("1", try ev(&it, "catch {clock scan GMT+1000 -base 100000000 -gmt 1}"));
}

test "clock scan of Tcl 9.1: the free form of 12 and 14 digits, the century, and an empty format" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("1992-10-23 23:59:59", try ev(&it, "clock format [clock scan 19921023235959 -gmt 1 -base 0] -format {%Y-%m-%d %T} -gmt 1"));
    try t.expectEqualStrings("1992-10-23 23:59:00", try ev(&it, "clock format [clock scan 199210232359 -gmt 1 -base 0] -format {%Y-%m-%d %T} -gmt 1"));
    try t.expectEqualStrings("1938", try ev(&it, "clock format [clock scan 1/1/38 -gmt 1 -base 0] -format %Y -gmt 1"));
    try t.expectEqualStrings("1234483200", try ev(&it, "clock scan {} -format {} -gmt 1 -base 1234567890"));
    try t.expectEqualStrings("1", try ev(&it, "catch {clock scan {GMT +1000} -gmt 1 -base 0}"));
}

test "clock of Tcl 9.1: %Es, an optional %z at the end, and %j with %G" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("3600", try ev(&it, "clock format 0 -format %Es -timezone CET-1"));
    try t.expectEqualStrings("-3600", try ev(&it, "clock scan 0 -format %Es -timezone CET-1 -base 0"));
    try t.expectEqualStrings("1246386600", try ev(&it, "clock scan 2009-06-30T18:30:00 -format %Y-%m-%dT%H:%M:%S%z -gmt 1 -base 0"));
    try t.expectEqualStrings("31-12-2016", try ev(&it, "clock format [clock scan 366-2016 -format %j-%G -gmt 1 -base 0] -format %d-%m-%Y -gmt 1"));
}

test "clock scan of Tcl 9.1: an ambiguous year, an option list, and %Ej against %s" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("unable to convert input string: ambiguous year", try ev(&it, "catch {clock scan {19700106 00W014} -format {%Y%m%d %gW%V%u} -gmt 1 -base 0} m; set m"));
    try t.expectEqualStrings("bad option \"-bad\": must be -base, -format, -gmt, -locale, -timezone or -validate", try ev(&it, "catch {clock scan 0 -bad 1} m; set m"));
    try t.expectEqualStrings("43200 129600", try ev(&it, "list [clock scan {86400 2440588} -format {%s %Ej} -gmt 1 -base 0] [clock scan {0 2440589} -format {%s %Ej} -gmt 1 -base 0]"));
}

test "clock scan of Tcl 9.1: a unique start of a month name and a signed Julian day" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("979257600", try ev(&it, "clock scan {12 Ja 2001} -format {%d %b %Y} -gmt 1 -base 0"));
    try t.expectEqualStrings("1", try ev(&it, "catch {clock scan {12 Ju 2001} -format {%d %b %Y} -gmt 1 -base 0}"));
    try t.expectEqualStrings("-210866889600 -210866846400", try ev(&it, "list [clock scan -1 -format %J -gmt 1 -base 0] [clock scan -1.5 -format %EJ -gmt 1 -base 0]"));
}

test "clock scan of Tcl 9.1: the free form checks a time that daylight time skips" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("unable to convert input string: invalid time (does not exist in this time-zone)", try ev(&it, "catch {clock scan {2026-03-08 02:30:00} -timezone EST5EDT,M3.2.0,M11.1.0 -base 0} m; set m"));
    try t.expectEqualStrings("0", try ev(&it, "catch {clock scan {2026-03-08 02:30:00} -timezone EST5EDT,M3.2.0,M11.1.0 -base 0 -validate 0}"));
}

test "a deny of clock leaves no global variable" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    const before = try t.allocator.dupe(u8, try ev(&it, "lsort [info globals]"));
    defer t.allocator.free(before);
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try t.expectEqualStrings(before, try ev(&it, "lsort [info globals]"));
    try t.expectEqualStrings("", try ev(&it, "info commands clock"));
}

test "clock: a time or a count past the range of the calendar is an error" {
    const large = "integer value too large to represent";
    const date = "requested date too large to represent";
    const all = [_][2][]const u8{
        .{ "clock add 0 100000000000000000 days", large },
        .{ "clock add 0 9223372036854775807 years", large },
        .{ "clock add 0 -9223372036854775808 months", large },
        .{ "clock add 0 9223372036854775807 weeks", large },
        .{ "clock add 0 9223372036854775807 hours", large },
        .{ "clock add 0 9223372036854775807 minutes", large },
        .{ "clock add 9223372036854775807 1 second", large },
        .{ "clock add 9223372036854775807 1 day -timezone EST5EDT", large },
        .{ "clock add -9223372036854775808 0 months -timezone EST5EDT", large },
        .{ "clock scan 12:00 -base 9223372036854775807", large },
        .{ "clock scan 12 -format %H -base -9223372036854775808", large },
        .{ "clock scan {Stardate 9223372036854775807.9} -format %Q", date },
        .{ "clock scan 999999999999999999 -format %J", date },
    };
    const nine = [_][2][]const u8{
        .{ "clock format 9223372036854775807 -timezone +0100", large },
        .{ "clock add 0 -9223372036854775808 weekdays", large },
        .{ "clock scan {now + 9223372036854775807 weeks} -base 0", large },
        .{ "clock scan {+9223372036854775807 seconds} -base 10", large },
        .{ "clock scan 9223372036854775807 -format %Es", large },
        .{ "clock scan -99999999999999999 -format %J", date },
        .{ "tcl::unsupported::clock::configure -year-century -9223372036854775808", large },
    };
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.clock));
        try it.setTclVersion(v);
        for ([_][]const [2][]const u8{ &all, if (v == .v9_1) &nine else &.{} }) |cases| for (cases) |c| {
            try it.setVar("s", .{ .str = c[0] });
            t.expectEqualStrings(c[1], try ev(&it, "list [catch $s m] $m; set m")) catch |e| {
                std.debug.print("script: {s}\n", .{c[0]});
                return e;
            };
        };
        // The largest counts that fit still work.
        try t.expectEqualStrings("9223372036854775807 9467085600000 4417973280000000000", try ev(&it, "list [clock add 0 9223372036854775807 seconds] [clock add 0 300000 years -gmt 1] [clock add 0 140000000000 years -gmt 1]"));
        // A number of the rule of a zone past the days of a year.
        try t.expectEqualStrings("1 1", try ev(&it, "list [catch {clock add 0 1 day -timezone <a>5<b>4,J99999999999999999999,1}] [catch {clock add 0 1 day -timezone <a>5<b>4,M3.99999999999999999999.0,M11.1.0}]"));
    }
}

test "clock format of Tcl 8.6 takes each time of 64 bits, and Tcl 9.1 gives an error (#2599)" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.clock));
        try it.setTclVersion(v);
        // Each conversion, in zones before and after UTC and with a rule.
        const got = try ev(&it,
            \\set r {}
            \\foreach n {0x7fffffffffffffff -0x8000000000000000 0x7ffffffffffffff0 5000000000000000000} {
            \\  foreach z {:UTC <a>-14 <b>+12 EST5EDT} {
            \\    lappend r [catch {clock format $n -format %s -timezone $z} m] $m
            \\    foreach c {a A b B c C d D e g G h H I j J k l m M N p P Q r R S T u U V w W x X y Y z Z + Ec EC Ed EE EH Ej EJ Ey EY Od} {catch {clock format $n -format %$c -timezone $z}}
            \\  }
            \\}
            \\lsort -unique $r
        );
        try t.expectEqualStrings(if (v == .v9_1) "1 {integer value too large to represent}" else "-9223372036854775808 0 5000000000000000000 9223372036854775792 9223372036854775807", got);
    }
}

test "time and timerate use one compute unit for each run of an empty script" {
    for ([_][]const u8{ "time {} 1000000", "timerate {} 50", "timerate {} 9223372036854775807 1000000" }) |s| {
        var it: tcl.Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.clock));
        it.compute_limit = 100;
        try t.expectError(error.TclError, it.eval(s));
        try t.expectEqualStrings("compute limit reached", try it.str(it.result));
    }
}

test "-locale system on Windows has the formats of the Control Panel (#2612)" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    try it.setTclVersion(.v9_1);
    // A registry of the test, as clock.test of Tcl has: the formats of
    // the Control Panel, with a quoted run, and the hook of clock.tcl.
    try t.expectEqualStrings("{1970-01-01 at 00:00} {Thursday, 01 January 1970} 1", try ev(&it,
        \\proc ::tcl::clock::registry {cmd path key} {
        \\    dict get {sShortDate {yyyy-MM-dd} sLongDate {dddd, dd MMMM yyyy} sTimeFormat {'at' HH:mm}} $key
        \\}
        \\rename ::tcl::clock::_hasRegistry ::tcl::clock::_old
        \\proc ::tcl::clock::_hasRegistry {} {return 1}
        \\::tcl::clock::ClearCaches
        \\set r [list [clock format 0 -timezone :UTC -locale system -format {%x %X}] [clock format 0 -timezone :UTC -locale system -format %Ex]]
        \\# ClearCaches drops the formats: with no registry the system
        \\# locale has the formats of the current locale again.
        \\proc ::tcl::clock::_hasRegistry {} {return 0}
        \\::tcl::clock::ClearCaches
        \\lappend r [string equal [clock format 0 -timezone :UTC -locale system -format %x] [clock format 0 -timezone :UTC -format %x]]
    ));
    // A registry that gives an error for each value gives no format: the
    // formats of the current locale.
    try t.expectEqualStrings("1", try ev(&it,
        \\proc ::tcl::clock::registry {args} {error "no such value"}
        \\proc ::tcl::clock::_hasRegistry {} {return 1}
        \\::tcl::clock::ClearCaches
        \\string equal [clock format 0 -timezone :UTC -locale system -format %x] [clock format 0 -timezone :UTC -format %x]
    ));
}
