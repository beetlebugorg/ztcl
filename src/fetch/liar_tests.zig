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

test "ztcl::fetch get: -timeout ends an https reply whose server reads no answer" {
    try tlsLie(.updates_and_data, "-timeout 1500");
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
