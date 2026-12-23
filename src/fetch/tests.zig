//! Tests of the module `ztcl::fetch`, and of `ztcl::process wait`.
//!
//! A server in the same interpreter listens on 127.0.0.1 and gives the
//! raw replies of the array `reply`, so a test can send a reply that is
//! cut, too large, or no reply at all. The tests write each hostile
//! archive themselves, one header at a time. After each refusal, the
//! folder has the same files as before: no part file, and no file of the
//! archive.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("../ztcl.zig");
const modules = @import("../modules.zig");
const testkit = @import("../testkit.zig");
const Cap = tcl.interp.Capability;
const gpa = std.testing.allocator;

fn now(_: ?*anyopaque) i64 {
    return tcl.proc.nowMs() * 1000;
}

fn sleep(_: ?*anyopaque, micros: i64) void {
    tcl.proc.sleepMs(@intCast(@max(1, @divFloor(micros, 1000))));
}

const file_caps = @backingInt(Cap.file) | @backingInt(Cap.channels);
const net_caps = file_caps | @backingInt(Cap.package) | @backingInt(Cap.socket) | @backingInt(Cap.event) | @backingInt(Cap.clock);

const prelude =
    \\package require ztcl::fetch
    \\file delete -force $top
    \\file mkdir $top
    \\proc put {path data} {
    \\    set f [open $path wb]; puts -nonewline $f $data; close $f
    \\}
    \\proc slurp {path} {
    \\    set f [open $path rb]; set d [read $f]; close $f; return $d
    \\}
    \\# The names below the test folder.
    \\proc names {{dir {}}} {
    \\    set out {}
    \\    foreach n [lsort [glob -nocomplain -directory $::top/$dir -tails * .*]] {
    \\        if {$n in {. ..}} continue
    \\        lappend out $dir$n
    \\        if {[file type $::top/$dir$n] eq "directory"} {lappend out {*}[names $dir$n/]}
    \\    }
    \\    return $out
    \\}
    \\# The error code of a script, or its result after "ok".
    \\proc code {script} {
    \\    if {[catch {uplevel 1 $script} m o]} {return [dict get $o -errorcode]}
    \\    return [list ok $m]
    \\}
    \\# One entry of a tar archive.
    \\proc entry {name type {data {}} {link {}} {mode 0000644}} {
    \\    set size [format %011o [string length $data]]
    \\    set head [binary format a100a8a8a8a12a12 $name $mode 0000000 0000000 $size 00000000000]
    \\    set tail [binary format a1a100a6a2a247 $type $link ustar 00 {}]
    \\    binary scan "$head        $tail" cu* bytes
    \\    set sum [format "%06o\0 " [tcl::mathop::+ {*}$bytes]]
    \\    append head $sum $tail $data
    \\    return [append head [string repeat \0 [expr {-[string length $data] & 511}]]]
    \\}
    \\proc archive {args} {return [join $args {}][string repeat \0 1024]}
    \\
;

const server =
    \\proc accept {ch host port} {
    \\    fconfigure $ch -translation binary -blocking 0
    \\    set ::head($ch) {}
    \\    fileevent $ch readable [list serve $ch]
    \\}
    \\proc serve {ch} {
    \\    append ::head($ch) [read $ch]
    \\    if {[string first \r\n\r\n $::head($ch)] < 0} {
    \\        if {[eof $ch]} {close $ch}
    \\        return
    \\    }
    \\    fileevent $ch readable {}
    \\    lappend ::seen $::head($ch)
    \\    regexp {^GET (\S+)} $::head($ch) -> path
    \\    if {$path eq "/hang"} return
    \\    puts -nonewline $ch $::reply($path)
    \\    close $ch
    \\}
    \\proc listen {} {
    \\    return 127.0.0.1:[lindex [fconfigure [socket -server accept -myaddr 127.0.0.1 0] -sockname] 2]
    \\}
    \\proc say {path status body args} {
    \\    set r "HTTP/1.1 $status\r\nContent-Length: [string length $body]\r\n"
    \\    foreach h $args {append r $h\r\n}
    \\    set ::reply($path) $r\r\n$body
    \\}
    \\set seen {}
    \\set at [listen]
    \\set u http://$at
    \\
;

/// Runs a script in a folder of its own and compares its result. With
/// `jail`, the interpreter has the folder of the test as its root. The
/// script runs in each release of Tcl, since each has its own `http`.
fn run(jail: bool, caps: u64, script: []const u8, expect: []const u8) !void {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |release| try runIn(release, jail, caps, script, expect);
}

fn runIn(release: tcl.interp.TclVersion, jail: bool, caps: u64, script: []const u8, expect: []const u8) !void {
    if (modules.find("ztcl::fetch") == null) return error.SkipZigTest;
    defer testkit.removeOwn("ztcl-fetch");
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    if (jail) try tcl.fsroot.setRoot(&it, ".zig-cache") else try tcl.fsroot.setHost(&it);
    try it.allow(caps);
    try it.setTclVersion(release);
    it.hosts.event = .{ .now = now, .sleep = sleep };
    it.hosts.clock = .{ .now = now };
    const top = try testkit.own(gpa, ".zig-cache/ztcl-fetch");
    defer gpa.free(top);
    try it.setVar("top", .{ .str = if (jail) top[".zig-cache".len..] else top });
    _ = try testkit.eval(&it, prelude);
    // A test that waits for a reply that never comes ends with an error.
    if (caps & @backingInt(Cap.event) != 0) _ = try testkit.eval(&it, "after 120000 {foreach c [chan names sock*] {catch {close $c}}; foreach t [info vars ::http::\\[0-9\\]*] {catch {http::reset $t test}}}");
    if (caps & @backingInt(Cap.socket) != 0) _ = try testkit.eval(&it, server);
    try std.testing.expectEqualStrings(expect, try testkit.eval(&it, script));
}

test "ztcl::fetch needs file and channels, and get needs socket" {
    if (modules.find("ztcl::fetch") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {ZT PACKAGE CAPABILITY channels}", try testkit.eval(&it, "list [catch {package require ztcl::fetch} m o] [dict get $o -errorcode]"));
    try run(false, file_caps | @backingInt(Cap.package), "list [catch {ztcl::fetch get http://127.0.0.1:1/ $top/x}] [names]", "1 {}");
}

test "ztcl::fetch get: a file, its hash, redirects, chunks, and a coding" {
    try run(false, net_caps,
        \\set data [string repeat "\x00\xff\r\nlamp" 5000]
        \\put $top/want $data
        \\set hash [ztcl::fetch sha256 $top/want]
        \\say /a "200 OK" $data
        \\say /d/r1 "302 Found" [string repeat x 9000] "Location: ../d/./r2?q=1#frag"
        \\say /d/r2?q=1 "301 Moved" gone "location: //$at/a"
        \\set reply(/chunks) "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"
        \\say /gz "200 OK" [zlib gzip $data] "Content-Encoding: gzip"
        \\say /empty "200 OK" ""
        \\set r [ztcl::fetch get -sha256 [string toupper $hash] $u/d/r1 $top/a]
        \\set out [list [expr {[slurp $top/a] eq $data}] [expr {$r eq [dict create url $u/a size 40000 sha256 $hash]}]]
        \\ztcl::fetch get $u/chunks $top/a
        \\lappend out [slurp $top/a]
        \\ztcl::fetch get $u/gz $top/gz
        \\lappend out [expr {[zlib gunzip [slurp $top/gz]] eq $data}]
        \\lappend out [dict get [ztcl::fetch get $u/empty $top/e] size] [names]
    , "1 1 abcde 1 0 {a e gz want}");
}

test "ztcl::fetch get: each refusal keeps the target and leaves no file" {
    try run(false, net_caps,
        \\put $top/f old
        \\set zero [string repeat 0 64]
        \\say /a "200 OK" hello
        \\say /404 "404 Not Found" no
        \\say /loop "302 Found" "" "Location: /loop"
        \\say /far "302 Found" "" "Location: http://192.0.2.1/a"
        \\say /file "302 Found" "" "Location: file:///etc/passwd"
        \\say /none "302 Found" ""
        \\set reply(/cut) "HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\nhello"
        \\set reply(/cutchunk) "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n50\r\nhello"
        \\set reply(/big) "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n400\r\n[string repeat x 1024]\r\n0\r\n\r\n"
        \\set reply(/bomb) "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n[zlib gzip [string repeat x 100000]]"
        \\set reply(/quiet) ""
        \\set out {}
        \\foreach {path opts} [list /a [list -sha256 $zero] /404 {} /loop {} /loop {-redirects 0} /file {} /none {} \
        \\        /cut {} /cutchunk {} /big {-maxbytes 1023} /a {-maxbytes 4} /quiet {} /hang {-timeout 50}] {
        \\    lappend out [lrange [code {ztcl::fetch get {*}$opts $u$path $top/f}] 0 3]
        \\}
        \\# The policy of the network is for each redirect: the default is loopback.
        \\lappend out [catch {ztcl::fetch get $u/far $top/f} m] [string match {*192.0.2.1*} $m]
        \\# A reply with a coding is never decoded, so the limit is for its bytes.
        \\lappend out [expr {[dict get [ztcl::fetch get -maxbytes 1000 $u/bomb $top/b] size] < 1000}]
        \\lappend out [slurp $top/f] [names]
        \\lappend out [code {ztcl::fetch get ftp://x/ $top/f}] [code {ztcl::fetch get $u/a $top}] [code {ztcl::fetch get -sha256 12 $u/a $top/f}]
        \\join $out \n
    ,
        \\ZTCL FETCH HASH 0000000000000000000000000000000000000000000000000000000000000000
        \\ZTCL FETCH STATUS 404
        \\ZTCL FETCH REDIRECT
        \\ZTCL FETCH REDIRECT
        \\ZTCL FETCH URL file:///etc/passwd
        \\ZTCL FETCH STATUS 302
        \\ZTCL FETCH CUT
        \\ZTCL FETCH CUT
        \\ZTCL FETCH LIMIT
        \\ZTCL FETCH LIMIT
        \\ZTCL FETCH CUT
        \\ZTCL FETCH TIMEOUT
        \\1
        \\1
        \\1
        \\old
        \\b f
        \\ZTCL FETCH URL ftp://x/
        \\ZTCL FETCH FILE
        \\ZTCL FETCH VALUE
    );
}

test "ztcl::fetch get: -headers go only to the first server, and https never goes to http" {
    try run(false, net_caps,
        \\set other [listen]
        \\say /a "302 Found" "" "Location: /b"
        \\say /b "302 Found" "" "Location: http://$other/c"
        \\say /c "200 OK" done
        \\ztcl::fetch get -headers {Authorization secret} $u/a $top/f
        \\set out {}
        \\foreach s $seen {lappend out [regexp {Authorization: secret} $s]}
        \\# The first request goes to https with a fake request.
        \\rename ztcl::fetch::Request {}
        \\proc ztcl::fetch::Request {url args} {return {302 "302 Found" http://127.0.0.1/x}}
        \\lappend out [code {ztcl::fetch get https://127.0.0.1/ $top/g}] [names]
    , "1 1 0 {ZTCL FETCH REDIRECT} f");
}

test "ztcl::fetch get: a link at the part name or at the target is not followed" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try run(false, net_caps,
        \\say /a "200 OK" new
        \\put $top/safe old
        \\file link -symbolic $top/f.part0 safe
        \\file link -symbolic $top/f safe
        \\ztcl::fetch get $u/a $top/f
        \\list [slurp $top/safe] [slurp $top/f] [file type $top/f] [names]
    , "old new file {f f.part0 safe}");
}

test "ztcl::fetch extract: files, folders, gzip, -strip, and -only" {
    for ([_]bool{ false, true }) |jail| try run(jail, file_caps | @backingInt(Cap.package),
        \\set tar [archive [entry ./ 5] [entry p-1/ 5] [entry p-1/bin/run 0 "#!/bin/sh\n" {} 0004755] \
        \\    [entry p-1/doc/a.txt 0 hello] [entry p-1/doc/b.txt 1 {} p-1/doc/a.txt] [entry top 0 t]]
        \\put $top/a.tar $tar
        \\put $top/a.tgz [zlib gzip $tar]
        \\set out [list [ztcl::fetch extract $top/a.tar $top/x] [names x/]]
        \\lappend out [slurp $top/x/p-1/doc/b.txt]
        \\# An empty folder is replaced.
        \\file mkdir $top/y
        \\lappend out [ztcl::fetch extract -strip 1 $top/a.tgz $top/y/] [names y/]
        \\ztcl::fetch extract -only p-1/doc -strip 2 $top/a.tgz $top/z
        \\lappend out [names z/] [code {ztcl::fetch extract -only p-1/do $top/a.tgz $top/w}]
        \\lappend out [code {ztcl::fetch extract $top/a.tgz $top/z}] [code {ztcl::fetch extract $top/a.tgz $top/a.tar}]
        \\lappend out [glob -nocomplain -directory $top -tails *.part*]
        \\join $out \n
    ,
        \\files 4 links 0 bytes 21
        \\x/p-1 x/p-1/bin x/p-1/bin/run x/p-1/doc x/p-1/doc/a.txt x/p-1/doc/b.txt x/top
        \\hello
        \\files 3 links 0 bytes 20
        \\y/bin y/bin/run y/doc y/doc/a.txt y/doc/b.txt
        \\z/a.txt z/b.txt
        \\ZTCL FETCH EMPTY
        \\ZTCL FETCH EXISTS
        \\ZTCL FETCH EXISTS
        \\
    );
}

test "ztcl::fetch extract: links inside the folder, and the modes" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try run(false, file_caps | @backingInt(Cap.package),
        \\put $top/a.tar [archive [entry lib/so.1 0 code {} 0006755] [entry lib/so 2 {} so.1] [entry bin/l 2 {} ../lib/so] [entry gone 2 {} lib/none]]
        \\set r [ztcl::fetch extract $top/a.tar $top/x]
        \\list $r [slurp $top/x/bin/l] [file readlink $top/x/bin/l] [file type $top/x/gone] [expr {[file attributes $top/x/lib/so.1 -permissions] & 0o7100}]
    , "{files 1 links 3 bytes 4} code ../lib/so link 64");
}

test "ztcl::fetch get: a reply cut in its header, or with a bad length, is no success" {
    try run(false, net_caps,
        \\put $top/f old
        \\set ok "HTTP/1.1 200 OK\r\n"
        \\set reply(/head) "${ok}Content-Length: 50\r\n"
        \\set reply(/name) "${ok}Content-Le"
        \\set reply(/status) "HTTP/1.1 200"
        \\set reply(/large) "${ok}Content-Length: 5000000000\r\n\r\nhello"
        \\set reply(/neg) "${ok}Content-Length: -5\r\n\r\nhello"
        \\set reply(/two) "${ok}Content-Length: 50\r\nContent-Length: 5\r\n\r\nhello"
        \\set reply(/negchunk) "${ok}Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n-2\r\nxx\r\n\r\n"
        \\set reply(/gzip) "${ok}Transfer-Encoding: gzip\r\n\r\nhello"
        \\set out {}
        \\foreach path {/head /name /status /large /neg /two /negchunk /gzip} {
        \\    lappend out [lindex [code {ztcl::fetch get -maxbytes 9000000000 $u$path $top/f}] 2]
        \\}
        \\lappend out [slurp $top/f] [names]
        \\# An empty body has no coding to undo.
        \\set reply(/none) "${ok}Content-Encoding: deflate\r\nContent-Length: 0\r\n\r\n"
        \\lappend out [dict get [ztcl::fetch get $u/none $top/f] size]
    , "CUT CUT CUT CUT REPLY REPLY REPLY REPLY old f 0");
}

test "ztcl::fetch get: the header lines of a reply have a limit" {
    try run(false, net_caps,
        \\set ok "HTTP/1.1 200 OK\r\n"
        \\set big 1100000
        \\set reply(/heads) $ok[string repeat "X: y\r\n" [expr {$big / 6}]]
        \\set reply(/line) $ok[string repeat y $big]
        \\set reply(/interim) [string repeat "HTTP/1.1 100 Continue\r\n\r\n" [expr {$big / 25}]]
        \\set reply(/blank) "${ok}Transfer-Encoding: chunked\r\n\r\n[string repeat \r\n [expr {$big / 2}]]"
        \\set reply(/trailer) "${ok}Transfer-Encoding: chunked\r\n\r\n0\r\n[string repeat "a: b\r\n" [expr {$big / 6}]]"
        \\set out {}
        \\foreach path {/heads /line /interim /blank /trailer} {
        \\    lappend out [lindex [code {ztcl::fetch get -maxbytes 1000 $u$path $top/f}] 2]
        \\}
        \\# Many small chunks are data, and they have no such limit.
        \\set reply(/small) "${ok}Transfer-Encoding: chunked\r\n\r\n[string repeat "1;name=0123456789abcdef\r\nx\r\n" 50000]0\r\n\r\n"
        \\lappend out [dict get [ztcl::fetch get $u/small $top/f] size]
    , "REPLY REPLY REPLY REPLY REPLY 50000");
}

test "http: the time of -timeout ends a loop that does not come back to the event loop" {
    try run(false, net_caps,
        \\package require http
        \\set reply(/a) "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\nx\r\n0\r\n\r\n"
        \\set t [http::geturl $u/a -timeout 60000 -command list]
        \\set ${t}(deadline) 0
        \\http::wait $t
    , "timeout");
}

test "ztcl::fetch get: -timeout holds for the connect and for the TLS handshake" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    // The system completes the connect, and no one answers the handshake.
    try run(false, net_caps,
        \\set t0 [clock milliseconds]
        \\set c [code {ztcl::fetch get -timeout 200 https://$at/ $top/f}]
        \\list $c [expr {[clock milliseconds] - $t0 < 10000}] [names]
    , "{ZTCL FETCH TIMEOUT} 1 {}");
    try run(false, net_caps,
        \\proc hold {ch args} {fconfigure $ch -blocking 0; puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nabc"; flush $ch}
        \\set part 127.0.0.1:[lindex [fconfigure [socket -server hold -myaddr 127.0.0.1 0] -sockname] 2]
        \\list [code {ztcl::fetch get -idle 200 https://$at/ $top/f}] [code {ztcl::fetch get -idle 200 $u/hang $top/f}] \
        \\    [code {ztcl::fetch get -idle 200 http://$part/ $top/f}] [names]
    , "{ZTCL FETCH TIMEOUT} {ZTCL FETCH TIMEOUT} {ZTCL FETCH TIMEOUT} {}");
    if (builtin.os.tag != .linux) return;
    // A full queue of the server leaves the next connect with no answer.
    try runIn(.v9_1, false, net_caps,
        \\set port [lindex [fconfigure [socket -server list -backlog 1 -myaddr 127.0.0.1 0] -sockname] 2]
        \\for {set i 0} {$i < 6} {incr i} {lappend keep [socket -async 127.0.0.1 $port]}
        \\package require ztcl::tls
        \\list [catch {ztcl::tls socket -timeout 200 127.0.0.1 $port} m o] $m [dict get $o -errorcode]
    , "1 {TLS connection timed out after 200 ms} {ZTCL TLS TIMEOUT}");
}

test "ztcl::fetch extract: the folders that a path names count, and a long path is refused" {
    try run(false, file_caps | @backingInt(Cap.package),
        \\proc long {path} {
        \\    set n [expr {[string length $path] + 7}]
        \\    set rec "[expr {$n + ($n < 997 ? 3 : 4)}] path=$path\n"
        \\    return [entry x x $rec][entry y 0]
        \\}
        \\set all {}
        \\for {set i 0} {$i < 100} {incr i} {lappend all [long [format %03d $i]/[string repeat a/ 1500]f]}
        \\put $top/deep.tgz [zlib gzip [archive {*}$all]]
        \\set out [list [code {ztcl::fetch extract $top/deep.tgz $top/x}]]
        \\put $top/long.tar [archive [long [string repeat ab/ 1600]f]]
        \\lappend out [lrange [code {ztcl::fetch extract $top/long.tar $top/x}] 0 2]
        \\put $top/name.tar [archive [entry ok 0 x] [long [string repeat n 256]]]
        \\lappend out [lrange [code {ztcl::fetch extract $top/name.tar $top/x}] 0 2]
        \\put $top/two.tar [archive [entry a/b/f 0 x] [entry a/b/g 0 x]]
        \\lappend out [code {ztcl::fetch extract -maxfiles 3 $top/two.tar $top/x}] [names]
        \\lappend out [ztcl::fetch extract -maxfiles 4 $top/two.tar $top/x]
    , "{ZTCL FETCH LIMIT} {ZTCL FETCH PATH} {ZTCL FETCH PATH} {ZTCL FETCH LIMIT} {deep.tgz long.tar name.tar two.tar} {files 2 links 0 bytes 2}");
}

test "ztcl::fetch extract: an empty folder keeps its mode" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try run(false, file_caps | @backingInt(Cap.package),
        \\put $top/a.tar [archive [entry f 0 x]]
        \\set out {}
        \\foreach mode {0o700 0o750 0o555} {
        \\    file mkdir $top/x
        \\    file attributes $top/x -permissions $mode
        \\    ztcl::fetch extract $top/a.tar $top/x
        \\    lappend out [expr {([file attributes $top/x -permissions] & 0o7777) == $mode}] [slurp $top/x/f]
        \\    file attributes $top/x -permissions 0o755
        \\    file delete -force $top/x
        \\}
        \\set out
    , "1 x 1 x 1 x");
}

test "ztcl::fetch extract: the compute limit leaves no folder" {
    if (modules.find("ztcl::fetch") == null) return error.SkipZigTest;
    defer testkit.removeOwn("ztcl-fetch");
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(file_caps);
    const top = try testkit.own(gpa, ".zig-cache/ztcl-fetch");
    defer gpa.free(top);
    try it.setVar("top", .{ .str = top });
    _ = try testkit.eval(&it, prelude);
    _ = try testkit.eval(&it,
        \\set all {}
        \\for {set i 0} {$i < 50} {incr i} {lappend all [entry d$i/e/f 0 x]}
        \\put $top/a.tar [archive {*}$all]
    );
    var stopped: usize = 0;
    var units: u64 = 20;
    while (units < 100_000) : (units += 23) {
        it.compute_limit = units;
        const failed = if (it.eval("ztcl::fetch extract $top/a.tar $top/x")) |_| false else |_| true;
        it.compute_limit = std.math.maxInt(u64);
        if (!failed) break;
        stopped += 1;
        try std.testing.expectEqualStrings("a.tar", try testkit.eval(&it, "names"));
    }
    try std.testing.expect(stopped > 10 and units < 100_000);
}

// Each archive has a good file first, so a write before the check shows.
test "ztcl::fetch extract: a hostile archive writes nothing" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try run(false, file_caps | @backingInt(Cap.package),
        \\put $top/out old
        \\set pax "18 path=../evil.x\n"
        \\set cases [list \
        \\    absolute  [entry /tmp/evil 0 x] \
        \\    dotdot    [entry ../evil 0 x] \
        \\    inner     [entry a/../../evil 0 x] \
        \\    pax       [entry x x $pax][entry ok2 0 x] \
        \\    longname  [entry x L ../evil\0][entry ok2 0 x] \
        \\    linkabs   [entry l 2 {} /etc/passwd] \
        \\    linkup    [entry a/l 2 {} ../../out] \
        \\    linkvia   [entry d/e/up 2 {} ../..][entry q 2 {} d/e/up/../out] \
        \\    longlink  [entry x K ../../out\0][entry a/l 2 {} ok] \
        \\    through   [entry d 2 {} .][entry d/f 0 x] \
        \\    twice     [entry f 0 x][entry f/g 0 x] \
        \\    hardabs   [entry h 1 {} /etc/passwd] \
        \\    hardup    [entry h 1 {} ../out] \
        \\    hardlink  [entry l 2 {} ok][entry h 1 {} l] \
        \\    chardev   [entry null 3] \
        \\    blockdev  [entry disk 4] \
        \\    fifo      [entry pipe 6] \
        \\    sparse    [entry s S x]]
        \\set out {}
        \\foreach {name bad} $cases {
        \\    put $top/bad.tar [archive [entry ok 0 fine] $bad]
        \\    lappend out [list $name {*}[lrange [code {ztcl::fetch extract $top/bad.tar $top/x}] 0 3]]
        \\    if {[names] ne "bad.tar out" || [slurp $top/out] ne "old"} {lappend out [list WROTE [names]]}
        \\}
        \\# After -strip, the link is one folder nearer to the top.
        \\put $top/bad.tar [archive [entry a/b/l 2 {} ../../out]]
        \\lappend out [code {ztcl::fetch extract -strip 1 $top/bad.tar $top/x}] [names]
        \\# Tcl 8.6 has "file already exists".
        \\string map {"already " ""} [join $out \n]
    ,
        \\absolute ZTCL FETCH PATH /tmp/evil
        \\dotdot ZTCL FETCH PATH ../evil
        \\inner ZTCL FETCH PATH a/../../evil
        \\pax ZTCL FETCH PATH ../evil.x
        \\longname ZTCL FETCH PATH ../evil
        \\linkabs ZTCL FETCH LINK l
        \\linkup ZTCL FETCH LINK a/l
        \\linkvia ZTCL FETCH LINK q
        \\longlink ZTCL FETCH LINK a/l
        \\through POSIX EEXIST {file exists}
        \\twice POSIX EEXIST {file exists}
        \\hardabs ZTCL FETCH PATH h
        \\hardup ZTCL FETCH PATH h
        \\hardlink ZTCL FETCH PATH h
        \\chardev ZTCL FETCH KIND null
        \\blockdev ZTCL FETCH KIND disk
        \\fifo ZTCL FETCH KIND pipe
        \\sparse ZTCL FETCH KIND s
        \\ZTCL FETCH LINK a/b/l
        \\bad.tar out
    );
}

test "ztcl::fetch extract: the limits of the output, and bad data" {
    try run(false, file_caps | @backingInt(Cap.package),
        \\put $top/bomb [zlib gzip [archive [entry zeros 0 [string repeat \0 1000000]]]]
        \\put $top/many [archive [entry a 0 x] [entry b 0 x] [entry c 0 x]]
        \\put $top/copies [archive [entry a 0 [string repeat x 3000]] [entry b 1 {} a] [entry c 1 {} a]]
        \\put $top/cut [string range [slurp $top/many] 0 600]
        \\put $top/cutgz [string range [slurp $top/bomb] 0 end-9]
        \\put $top/text "no archive"
        \\set out {}
        \\foreach {file opts} {bomb {-maxbytes 1000000} many {-maxfiles 2} many {-maxbytes 4095} copies {-maxbytes 8999} cut {} cutgz {} text {}} {
        \\    lappend out [code {ztcl::fetch extract {*}$opts $top/$file $top/x}]
        \\}
        \\lappend out [names] [dict get [ztcl::fetch extract -maxbytes 9000 $top/copies $top/x] bytes]
        \\join $out \n
    ,
        \\ZTCL FETCH LIMIT
        \\ZTCL FETCH LIMIT
        \\ZTCL FETCH LIMIT
        \\ZTCL FETCH LIMIT
        \\ZTCL FETCH FORMAT
        \\ZTCL FETCH FORMAT
        \\ZTCL FETCH FORMAT
        \\bomb copies cut cutgz many text
        \\9000
    );
}

test "ztcl::fetch in a root folder: no path outside it, and no link" {
    try run(true, file_caps | @backingInt(Cap.package),
        \\put $top/a.tar [archive [entry ok 0 x] [entry l 2 {} ok]]
        \\list [code {ztcl::fetch extract $top/a.tar $top/x}] [catch {ztcl::fetch extract $top/a.tar /../../x}] \
        \\    [catch {ztcl::fetch sha256 /../../build.zig}] [names]
    , "{ZTCL FETCH LINK l} 1 1 a.tar");
}

test "ztcl::process wait: the end and the peak memory of a background process" {
    if (!tcl.proc.supported or builtin.os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try it.allow(@backingInt(Cap.exec) | @backingInt(Cap.channels));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("exited 3 1", try testkit.eval(&it,
        \\set p [exec /bin/sh -c {exit 3} &]
        \\set d [ztcl::process wait $p]
        \\list [dict get $d state] [dict get $d code] [expr {[dict get $d peak] > 65536}]
    ));
    // The process ends before the next `exec`, which drops it from
    // `tcl::process`. The record stays for `wait`.
    try std.testing.expectEqualStrings("7 7 0", try testkit.eval(&it,
        \\set p [exec /bin/sh -c {exit 7} &]
        \\set a [dict get [ztcl::process wait $p] code]
        \\exec /bin/sh -c {exit 0}
        \\list $a [dict get [ztcl::process wait $p] code] [llength [tcl::process list]]
    ));
    // A program with a string of 64 MiB has a larger peak than one with none.
    try std.testing.expectEqualStrings("1", try testkit.eval(&it,
        \\set small [dict get [ztcl::process wait [exec /bin/sh -c {:} &]] peak]
        \\set large [dict get [ztcl::process wait [exec /bin/sh -c {x=$(head -c 67108864 /dev/zero | tr '\0' x); :} &]] peak]
        \\# On Linux each peak is at least the memory of this test program.
        \\expr {$large >= $small && $large > 64000000}
    ));
    try std.testing.expectEqualStrings("{state running} {killed SIGKILL}", try testkit.eval(&it,
        \\set p [exec /bin/sh -c {exec sleep 30} &]
        \\set a [ztcl::process wait -timeout 20 $p]
        \\exec /bin/sh -c "kill -9 $p"
        \\set d [ztcl::process wait $p]
        \\list $a [list [dict get $d state] [dict get $d signal]]
    ));
    // The wait and the close of a channel give the same end, in each order.
    try std.testing.expectEqualStrings("9 {1 9} 9 {1 9} 9", try testkit.eval(&it,
        \\proc start {} {set c [open "|/bin/sh -c {echo hi; exit 9}"]; read $c; return $c}
        \\proc end {c} {list [catch {close $c} m o] [lindex [dict get $o -errorcode] 2]}
        \\set c [start]; set p [pid $c]
        \\set out [list [dict get [ztcl::process wait $p] code] [end $c]]
        \\set c [start]; set p [pid $c]
        \\lappend out [lindex [tcl::process status -wait $p] 1 2 2] [end $c] [dict get [ztcl::process wait $p] code]
    ));
    // A record is lost after 256 others.
    try std.testing.expectEqualStrings("0 {ZTCL PROCESS PID} 1", try testkit.eval(&it,
        \\set all {}
        \\for {set i 0} {$i < 260} {incr i} {
        \\    lappend all [set p [exec /bin/sh -c {exit 0} &]]
        \\    ztcl::process wait $p
        \\}
        \\exec /bin/sh -c {exit 0}
        \\list [dict get [ztcl::process wait [lindex $all end]] code] \
        \\    [expr {[catch {ztcl::process wait [lindex $all 0]} m o] ? [dict get $o -errorcode] : {}}] [string match {no record of the process *256 others*} $m]
    ));
    try std.testing.expectEqualStrings("{ZTCL PROCESS PID} {TCL LOOKUP INDEX option -x} {TCL VALUE PID}", try testkit.eval(&it,
        \\set out {}
        \\foreach c {{wait 1} {wait -x 1 2} {wait -1}} {catch {ztcl::process {*}$c} m o; lappend out [dict get $o -errorcode]}
        \\set out
    ));
}
