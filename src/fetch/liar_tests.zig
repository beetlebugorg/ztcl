//! Tests of `ztcl::fetch` against a server that lies, and against
//! archives that lie. Each server is on 127.0.0.1.
//!
//! `Quiet` of `tls_package_tests.zig` is the HTTPS server that sends
//! records with no data, and `testkit.Flood` sends plain replies with no
//! end.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const modules = @import("../modules.zig");
const kit = @import("tests.zig");
const testkit = @import("../testkit.zig");
const Quiet = @import("../tls_package_tests.zig").Quiet;
const Cap = tcl.interp.Capability;

/// A client of https with no check of the certificate: the one of the test
/// is self-signed.
const trust =
    \\package require http
    \\package require ztcl::tls
    \\http::register https 443 [list apply {{args} {
    \\    lassign [lrange $args end-1 end] host port
    \\    ztcl::tls socket -verify 0 $host $port
    \\}}]
    \\
;

fn tlsLie(lie: @FieldType(Quiet, "lie"), opts: []const u8) !void {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var t: Quiet = .{ .lie = lie };
    const port = try t.start();
    defer t.stop();
    var buf: [1024]u8 = undefined;
    try kit.runIn(.v9_1, false, kit.net_caps, try std.fmt.bufPrint(&buf,
        \\{s}set t0 [clock milliseconds]
        \\set c [code {{ztcl::fetch get {s} https://127.0.0.1:{d}/ $top/f}}]
        \\list $c [expr {{[clock milliseconds] - $t0 < 3000}}] [names]
    , .{ trust, opts, port }), "{ZTCL FETCH TIMEOUT} 1 {}");
}

test "ztcl::fetch get: -timeout and -idle end an https reply of empty records" {
    try tlsLie(.empty, "-timeout 500 -idle 0");
    try tlsLie(.empty, "-idle 500");
}

test "ztcl::fetch get: -timeout and -idle end an https reply of requests for new keys" {
    try tlsLie(.updates, "-timeout 500 -idle 0");
    try tlsLie(.updates, "-idle 500");
}

// The answers block the client only when the send buffer of the system is
// full, and 4 MB take longer than this test. `loopback` of
// tls/server_vectors.zig checks that the client writes no answer in a read.
test "ztcl::fetch get: -timeout ends an https reply whose server reads no answer" {
    try tlsLie(.updates_and_data, "-timeout 1500");
}

test "ztcl::fetch get: -idle ends a handshake of https that comes one byte at a time" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    // The start of a record of 16,384 bytes. New bytes give no new time.
    try kit.run(false, kit.net_caps,
        \\proc drip {ch byte} {
        \\    if {[catch {puts -nonewline $ch $byte; flush $ch}]} {catch {close $ch}; return}
        \\    after 20 [list drip $ch \x02]
        \\}
        \\proc hello {ch args} {
        \\    fconfigure $ch -translation binary -blocking 0
        \\    puts -nonewline $ch \x16\x03\x03\x40\x00
        \\    drip $ch \x02
        \\}
        \\set port [lindex [fconfigure [socket -server hello -myaddr 127.0.0.1 0] -sockname] 2]
        \\set t0 [clock milliseconds]
        \\list [code {ztcl::fetch get -idle 300 https://127.0.0.1:$port/ $top/f}] [expr {[clock milliseconds] - $t0 < 3000}] [names]
    , "{ZTCL FETCH TIMEOUT} 1 {}");
}

test "ztcl::fetch get: a redirect to a URL that no request can have" {
    try kit.run(false, kit.net_caps,
        \\put $top/f old
        \\set out {}
        \\foreach to [list http://127.0.0.1:99999/ http://:80/ "/a b" /%zz "/a\0b" file:///etc/passwd data:,x] {
        \\    say /r "302 Found" "" "Location: $to"
        \\    set c [code {ztcl::fetch get $u/r $top/f}]
        \\    lappend out [lrange $c 0 2] [llength $c]
        \\}
        \\# Two servers in one header are one bad URL.
        \\say /two "302 Found" "" "Location: /a" "Location: /b"
        \\lappend out [lrange [code {ztcl::fetch get $u/two $top/f}] 0 2]
        \\list [lsort -unique $out] [slurp $top/f] [names]
    , "{4 {ZTCL FETCH URL}} old f");
}

test "ztcl::fetch get: a first line of no HTTP server is no status 200" {
    try kit.run(false, kit.net_caps,
        \\set out {}
        \\foreach line {{garbage 200 garbage} {HTTP/1.1 2000 OK} {SSH-2.0-x_200} {<html>200</html>} {HTTP/1.1 20} {HTTP/1.1 200} {HTTP/1.0 200 OK}} {
        \\    set reply(/s) "$line\r\nContent-Length: 5\r\n\r\nhello"
        \\    lappend out [lindex [code {ztcl::fetch get $u/s $top/f}] 2]
        \\    file delete $top/f
        \\}
        \\set out
    , "REPLY REPLY REPLY REPLY REPLY {} {}");
}

test "ztcl::fetch get: a chunk of 2^63 bytes, and a coding that grows a thousand times" {
    try kit.run(false, kit.net_caps,
        \\set out {}
        \\foreach size {8000000000000000 7fffffffffffffff 10000000000000005 fffffffffffffff} {
        \\    set reply(/c) "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n$size\r\nhello\r\n0\r\n\r\n"
        \\    lappend out [lindex [code {ztcl::fetch get $u/c $top/f}] 2]
        \\}
        \\set z [zlib gzip [string repeat \0 5000000]]
        \\say /z "200 OK" $z "Content-Encoding: gzip"
        \\lappend out [expr {[dict get [ztcl::fetch get -maxbytes 10000 $u/z $top/z] size] == [string length $z]}] [names]
    , "REPLY REPLY REPLY CUT 1 z");
}

/// A server that sends `part` with no end after `head`, against `get` with
/// the options `opts`. `want` is the error. The server ends by itself after 40 s,
/// so with no limit another error comes. Only `TIMEOUT` is a question of the
/// clock: a busy computer needs more than 8 s for the 80,000 lines of a
/// header.
fn endless(head: []const u8, part: []const u8, opts: []const u8, want: []const u8) !void {
    if (modules.find("ztcl::fetch") == null) return error.SkipZigTest;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |release| {
        var f: testkit.Flood = .{ .head = head, .part = part, .ms = 40_000 };
        const port = try f.start();
        defer f.stop();
        var buf: [512]u8 = undefined;
        var expect: [64]u8 = undefined;
        try kit.runIn(release, false, kit.net_caps, try std.fmt.bufPrint(&buf,
            \\set t0 [clock milliseconds]
            \\set c [code {{ztcl::fetch get {s} http://127.0.0.1:{d}/ $top/f}}]
            \\list $c [expr {{[clock milliseconds] - $t0 < {d}}}] [names]
        , .{ opts, port, @as(u32, if (std.mem.eql(u8, want, "TIMEOUT")) 4000 else 60_000) }), try std.fmt.bufPrint(&expect, "{{ZTCL FETCH {s}}} 1 {{}}", .{want}));
    }
}

test "ztcl::fetch get: a reply with no end stops at a limit" {
    const ok = "HTTP/1.1 200 OK\r\n";
    // A body to the end of the connection, and one with a length.
    try endless(ok ++ "\r\n", "x", "-maxbytes 3000000", "LIMIT");
    try endless(ok ++ "\r\n", "x", "-timeout 300", "TIMEOUT");
    try endless(ok ++ "Content-Length: 900000000000\r\n\r\n", "x", "", "LIMIT");
    // The body of a redirect has the limit too.
    try endless("HTTP/1.1 302 Found\r\nLocation: /\r\n\r\n", "x", "-maxbytes 3000000", "LIMIT");
    // Lines that are no data.
    try endless("X", "X", "", "REPLY");
    try endless(ok, "X: yyyyyyyy\r\n", "", "REPLY");
    try endless(ok ++ "Transfer-Encoding: chunked\r\n\r\n1;", "e", "", "REPLY");
}

/// The Tcl side of the archives that lie: `raw` is `entry` of the prelude
/// with a size field of its own.
const raw =
    \\proc raw {name type size {data {}}} {
    \\    set head [binary format a100a8a8a8a12a12 $name 0000644 0000000 0000000 $size 00000000000]
    \\    set tail [binary format a1a100a6a2a247 $type {} ustar 00 {}]
    \\    binary scan "$head        $tail" cu* bytes
    \\    append head [format "%06o\0 " [tcl::mathop::+ {*}$bytes]] $tail $data
    \\    return [append head [string repeat \0 [expr {-[string length $data] & 511}]]]
    \\}
    \\
;

test "ztcl::fetch extract: a size in the header that is not true" {
    try kit.run(false, kit.file_caps | @backingInt(Cap.package), raw ++
        \\set out {}
        \\foreach {name bad} [list \
        \\    more    [raw s 0 00000011610 abc] \
        \\    less    [raw s 0 00000000005 [string repeat a 2000]] \
        \\    huge    [raw s 0 777777777777] \
        \\    base256 [raw s 0 [binary format H* 80000000ffffffffffffffff]] \
        \\    minus   [raw s 0 [binary format H* ffffffffffffffffffffffff]] \
        \\    digits  [raw s 0 99999999999] \
        \\    pax     [entry x x "29 size=18446744073709551615\n"][entry s 0] \
        \\    paxneg  [entry x x "11 size=-1\n"][entry s 0]] {
        \\    put $top/a.tar [archive [entry ok 0 fine] $bad]
        \\    lappend out $name [lindex [code {ztcl::fetch extract $top/a.tar $top/x}] 2]
        \\    if {[names] ne "a.tar"} {lappend out [list WROTE [names]]}
        \\}
        \\set out
    , "more FORMAT less FORMAT huge LIMIT base256 LIMIT minus LIMIT digits FORMAT pax LIMIT paxneg FORMAT");
}

test "ztcl::fetch extract: 200,000 empty folders, and two files with one name" {
    try kit.run(false, kit.file_caps | @backingInt(Cap.package),
        \\# 1,000 folders in one member of gzip, and that member 200 times.
        \\set some {}
        \\for {set i 0} {$i < 1000} {incr i} {append some [entry d$i/ 5]}
        \\set z [string repeat [zlib gzip $some] 200][zlib gzip [archive]]
        \\put $top/a.tgz $z
        \\set out [list [expr {[string length $z] < 5000000}] [code {ztcl::fetch extract $top/a.tgz $top/x}] [names]]
        \\# The later entry wins, also when it is of another kind.
        \\put $top/b.tar [archive [entry f 0 one] [entry f 0 two] [entry g 0 x] [entry g/ 5] [entry g/h 0 y]]
        \\lappend out [ztcl::fetch extract $top/b.tar $top/y] [slurp $top/y/f] [names y/]
    , "1 {ZTCL FETCH LIMIT} a.tgz {files 2 links 0 bytes 4} two {y/f y/g y/g/h}");
}

test "ztcl::fetch get: an error text has no control character of the server" {
    try kit.run(false, kit.net_caps,
        \\set reply(/title) "HTTP/1.1 404 \x1b\]0;x\x07\x9b2J\r\nContent-Length: 0\r\n\r\n"
        \\set reply(/to) "HTTP/1.1 302 Found\r\nLocation: file:///\x1b\[2J\r\n\r\n"
        \\set reply(/size) "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nz\x1b\[2J\r\n"
        \\set reply(/coding) "HTTP/1.1 200 OK\r\nTransfer-Encoding: x\x1b\[2J\r\n\r\n"
        \\set out {}
        \\foreach path {/title /to /size /coding} {
        \\    catch {ztcl::fetch get $u$path $top/f} m o
        \\    set all $m[dict get $o -errorinfo]
        \\    lappend out [regexp {[\x00-\x09\x0b-\x1f\x7f-\x9f]} $all] [regexp {\\x1b} $m]
        \\}
        \\set out
    , "0 1 0 1 0 1 0 1");
}

test "ztcl::fetch extract: an error text has no control character of the archive" {
    try kit.run(false, kit.file_caps | @backingInt(Cap.package),
        \\set out {}
        \\foreach bad [list [entry ../\x1b\[2J 0 x] [entry \x1b\[2J 3] [entry \x1b\[2J 0 x][entry \x1b\[2J/f 0 x]] {
        \\    put $top/a.tar [archive $bad]
        \\    catch {ztcl::fetch extract $top/a.tar $top/x} m o
        \\    lappend out [regexp {[\x00-\x1f\x7f-\x9f]} $m] [regexp {\\x1b\[2J} $m]
        \\}
        \\lappend out [names]
    , "0 1 0 1 0 1 a.tar");
}
