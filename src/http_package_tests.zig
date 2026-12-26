//! Tests of the package `http` (`lib/http.tcl` in Tcl 9.1 mode and
//! `lib/http8.tcl` in Tcl 8.6 mode) on loopback. A server in the same
//! interpreter answers each request with the bytes that a test gives,
//! so the tests reach the replies of a broken server. Each test runs in
//! both modes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const modules = @import("modules.zig");
const testkit = @import("testkit.zig");
const Cap = tcl.interp.Capability;

fn now(_: ?*anyopaque) i64 {
    return tcl.proc.nowMs() * 1000;
}

fn sleep(_: ?*anyopaque, micros: i64) void {
    tcl.proc.sleepMs(@intCast(@max(1, @divFloor(micros, 1000))));
}

/// `serve REPLY` listens on 127.0.0.1, sends REPLY to each client, and
/// closes the socket after 50 ms. `url` is its address.
const prelude =
    \\package require http
    \\proc bgerror {m} {lappend ::out "bgerror $m"}
    \\proc listen {accept} {
    \\    set srv [socket -server $accept -myaddr 127.0.0.1 0]
    \\    set ::url http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/
    \\    return $srv
    \\}
    \\proc serve {reply} {listen [list answer $reply]}
    \\proc answer {reply s a p} {
    \\    fconfigure $s -translation binary
    \\    puts -nonewline $s $reply
    \\    flush $s
    \\    after 50 [list close $s]
    \\}
    \\set out {}
    \\
;

const versions = [_]tcl.interp.TclVersion{ .v9_1, .v8_6 };

fn run(script: []const u8, expect: []const u8) !void {
    for (versions) |version| try runIn(version, script, expect);
}

fn runIn(version: tcl.interp.TclVersion, script: []const u8, expect: []const u8) !void {
    const gpa = std.testing.allocator;
    const full = try std.mem.concat(gpa, u8, &.{ prelude, script });
    defer gpa.free(full);
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try it.setTclVersion(version);
    try it.allow(@backingInt(Cap.package) | @backingInt(Cap.socket) | @backingInt(Cap.channels) |
        @backingInt(Cap.event) | @backingInt(Cap.clock));
    // The sockets are real, so the event loop runs in real time.
    it.hosts.event = .{ .now = now, .sleep = sleep };
    it.hosts.clock = .{ .now = now };
    const v = it.eval(full) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    try std.testing.expectEqualStrings(expect, try it.str(v));
}

test "http: a persistent socket serves one protocol" {
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    while {[gets $s line] >= 0} {
        \\        if {$line eq ""} {puts $s "HTTP/1.1 200 OK\nContent-Length: 0\n"; flush $s}
        \\    }
        \\    if {[eof $s]} {close $s}
        \\}
        \\# The command of the protocol counts its sockets.
        \\proc secure {args} {incr ::secure; socket {*}$args}
        \\set secure 0
        \\http::register secure 1 secure
        \\set srv [listen accept]
        \\foreach u [list $url $url secure[string range $url 4 end] secure[string range $url 4 end] $url] {
        \\    lappend out [http::status [http::geturl $u -keepalive 1 -timeout 2000]] $secure
        \\}
        \\# Each protocol goes to the same address through a proxy.
        \\regexp {//(.*):(\d+)/} $url - host port
        \\http::config -proxyhost $host -proxyport $port
        \\foreach u {http://a.test/ secure://a.test/ http://b.test/ secure://b.test/} {
        \\    lappend out [http::status [http::geturl $u -keepalive 1 -timeout 2000]] $secure
        \\}
        \\close $srv
        \\set out
    , "ok 0 ok 0 ok 1 ok 1 ok 1 ok 1 ok 1 ok 1 ok 1");
}

test "http: no part of a request adds a line to its head" {
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got [read $s]
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got] < 0} return
        \\    puts -nonewline $s "HTTP/1.1 204 No Content\r\n\r\n"
        \\    close $s
        \\}
        \\set srv [listen accept]
        \\proc filter {host} [list return [list 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]]
        \\http::config -proxyfilter filter
        \\# Gives the error, or the lines of the request that are not default.
        \\proc try1 {url args} {
        \\    set ::got ""
        \\    if {[catch {http::geturl $url -timeout 2000 {*}$args} t]} {
        \\        lappend ::out $t
        \\        return
        \\    }
        \\    http::cleanup $t
        \\    set lines {}
        \\    foreach l [split [string map {\r\n \n} [regsub {\r\n\r\n.*} $::got ""]] \n] {
        \\        if {$l ne "" && ![regexp {^(User-Agent|Proxy-Authorization|Accept|Accept-Encoding|Connection|Content-Length):} $l]} {lappend lines $l}
        \\    }
        \\    lappend ::out $lines
        \\}
        \\try1 "http://a\r\nContent-Length:5/p"
        \\try1 "http://\[a\r\nX: y\r\nZ: \]/p"
        \\try1 "http://a b/"
        \\try1 "http://a/x\r\nX: y" -strict 0
        \\try1 "http://a/x y" -strict 0
        \\try1 http://a/ -method "GET / HTTP/1.1\r\nX: y\r\nZ:"
        \\try1 http://a/ -protocol "1.1\r\nX: y"
        \\try1 http://a/ -headers [list "X\r\nY" 1]
        \\try1 http://a/ -headers [list X "1\r\nY: 2\0" " A b " 3 "" 4 "C\r\n" 5]
        \\try1 http://a/ -query q -type "t/x\r\nY: 2"
        \\http::config -useragent "u\r\nX: y" -accept "*/*\r\nX: y"
        \\# Tcl 8.6 has no -proxyauth.
        \\catch {http::config -proxyauth "p\r\nX: y"}
        \\try1 http://a_b.example:81/x?q#f\ g
        \\try1 http://b\u00fccher.example/\u00fc -strict 0
        \\close $srv
        \\set out
    , "{Illegal characters in URL host} {Illegal characters in URL host} {Illegal characters in URL host} {Illegal characters in URL path} {Illegal characters in URL path} {Illegal characters in -method} {Illegal characters in -protocol} {Illegal characters in a name of -headers} {{GET http://a/ HTTP/1.1} {Host: a} {X: 1Y: 2} {A-b: 3} {C: 5}} {{POST http://a/ HTTP/1.1} {Host: a} {Content-Type: t/xY: 2}} {{GET http://a_b.example:81/x?q HTTP/1.1} {Host: a_b.example:81}} {{GET http://bücher.example/ü HTTP/1.1} {Host: bücher.example}}");
}

test "http: a request that waits keeps the -proxyauth of its proxy" {
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    while {[gets $s line] >= 0} {
        \\        regexp {^Proxy-Authorization: (.*)} $line -> auth
        \\        if {$line ne ""} continue
        \\        lappend ::auths $auth
        \\        puts $s "HTTP/1.1 200 OK\nContent-Length: 0\n"
        \\        flush $s
        \\    }
        \\    if {[eof $s]} {close $s}
        \\}
        \\proc end {t} {if {[incr ::n] == 2} {set ::done 1}}
        \\# Tcl 8.6 has no -proxyauth.
        \\if {[dict exists [http::config] -proxyauth]} {
        \\    set srv [listen accept]
        \\    regexp {//(.*):(\d+)/} $url - host port
        \\    http::config -proxyhost $host -proxyport $port -proxyauth one
        \\    # The first request opens the socket, and the second one waits.
        \\    http::geturl http://a.test/ -keepalive 1 -timeout 2000 -command end
        \\    http::geturl http://a.test/ -keepalive 1 -timeout 2000 -command end
        \\    http::config -proxyhost other.test -proxyauth two
        \\    vwait ::done
        \\    close $srv
        \\} else {
        \\    set auths {one one}
        \\}
        \\set auths
    , "one one");
}

test "http 1.0: no part of a request adds a line to its head" {
    try run(
        \\package forget http
        \\package require -exact http 1.0
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got [read $s]
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got] < 0} return
        \\    puts -nonewline $s "HTTP/1.0 200 OK\r\n\r\n"
        \\    close $s
        \\}
        \\# Gives the error, or the lines of the request but Host.
        \\proc try1 {args} {
        \\    set ::got ""
        \\    if {[catch {http_get {*}$args} t]} {lappend ::out $t; return}
        \\    http_wait $t
        \\    set lines [split [string trimright [string map {\r\n \n} $::got] \n] \n]
        \\    lappend ::out [lsearch -all -inline -not $lines Host:*]
        \\}
        \\set srv [listen accept]
        \\http_config -accept "*/*\r\nX: y" -useragent "u\r\nX: y"
        \\try1 "${url}x\r\nX: y"
        \\try1 "${url}x y"
        \\try1 "${url}x\u010d\u010aX:\u01201"
        \\try1 $url -headers [list "X\r\nY" 1]
        \\try1 $url -headers [list "X:\u01201\u010d\u010aY" 1]
        \\try1 ${url}x -headers [list X "1\r\nY: 2"]
        \\http_config -useragent "u\u010d\u010aX: y"
        \\try1 ${url}x -headers [list X "1\u010d\u010aY: 2"]
        \\close $srv
        \\set out
    , "{Illegal characters in URL} {Illegal characters in URL} {Illegal characters in URL} {Illegal characters in a name of -headers} {Illegal characters in a name of -headers} {{GET /x HTTP/1.0} {Accept: */*X: y} {User-Agent: uX: y} {X: 1Y: 2}} {{GET /x HTTP/1.0} {Accept: */*X: y} {User-Agent: u??X: y} {X: 1??Y: 2}}");
}

test "http: -command runs after a refused connection, the first error" {
    try run(
        \\set srv [serve ""]
        \\close $srv
        \\set timer [after 10000 {set ::done "no callback"}]
        \\set t [http::geturl $url -command {apply {{t} {set ::done [http::status $t]}}}]
        \\vwait ::done
        \\lappend out $::done [string match "connect failed*connection refused" [lindex [http::error $t] 0]] \
        \\    [llength [http::error $t]]
    , "error 1 3");
}

test "http: a persistent socket goes to one request at a time" {
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    while {[gets $s line] >= 0} {
        \\        if {$line eq ""} {after 20 [list reply $s]; return}
        \\    }
        \\    if {[eof $s]} {close $s}
        \\}
        \\proc reply {s} {
        \\    catch {puts -nonewline $s "HTTP/1.1 200 OK\nContent-Length: 2\nConnection: close\n\nok"}
        \\    catch {close $s}
        \\}
        \\proc go {name} {
        \\    http::geturl $::url -keepalive 1 -timeout 1000 -command [list end $name]
        \\}
        \\# The reply to A starts C while B waits for the turn. The reply to D
        \\# ends E, which has the turn, and F waits behind it.
        \\proc end {name t} {
        \\    lappend ::out $name [http::status $t]
        \\    if {$name eq "A"} {go C}
        \\    if {$name eq "D"} {http::reset $::e}
        \\    if {$name eq "G"} {unset $::h}
        \\    if {[llength $::out] == $::want} {set ::done 1}
        \\}
        \\set srv [listen accept]
        \\set want 6
        \\go A; go B
        \\vwait ::done
        \\set want 12
        \\go D; set e [go E]; go F
        \\vwait ::done
        \\# The reply to G unsets the array of H, which has the turn.
        \\set want 16
        \\go G; set h [go H]; go I
        \\vwait ::done
        \\close $srv
        \\set out
    , "A ok B ok C ok D ok E reset F ok G ok I ok");
}

test "http: a reply that ends too soon does not have the status ok" {
    try run(
        \\set h "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        \\set c "${h}Transfer-Encoding: chunked\r\n\r\n"
        \\foreach reply [list \
        \\    "${h}Content-Length: 100\r\n\r\nab" "HTTP/1.1 200 OK\r\nContent-Ty" \
        \\    "${c}2\r\nab\r\n0\r\n\r\n" "${c}2\r\nab\r\n0\r\n" "${h}\r\nab"] {
        \\    set srv [serve $reply]
        \\    set t [http::geturl $url]
        \\    close $srv
        \\    lappend out [http::status $t] [http::data $t]
        \\}
        \\foreach reply [list "${c}10\r\nab" "${c}2\r\nab\r\n" "${h}Content-Encoding: gzip\r\nContent-Length: 100\r\n\r\nab"] {
        \\    set srv [serve $reply]
        \\    set t [http::geturl $url -command {set ::done}]
        \\    vwait ::done
        \\    close $srv
        \\    lappend out [http::status $t] [http::data $t] [lindex [http::error $t] 0]
        \\}
        \\set srv [serve "${h}Content-Length: 100\r\n\r\nab"]
        \\lappend out [http::status [http::geturl $url -handler {apply {{s t} {string length [read $s 10]}}}]]
    , "eof ab eof {} ok ab ok ab ok ab error ab {error in chunked encoding - fetch terminated} error ab {error in chunked encoding - fetch terminated} error ab {data error} eof");
}

test "http: a Host in -headers takes the place of the default" {
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    while {[gets $s line] >= 0} {
        \\        if {[string match -nocase host:* $line]} {lappend ::out $line}
        \\        if {$line eq ""} {puts $s "HTTP/1.1 204 No Content\n"; close $s; return}
        \\    }
        \\}
        \\set srv [listen accept]
        \\http::geturl $url -headers {Host foo.example}
        \\http::geturl $url -headers {hOST bar.example}
        \\http::geturl $url -headers {Host a.example host b.example}
        \\http::geturl $url -headers {Host {}}
        \\close $srv
        \\lappend out [expr {"Host: [string trim [string range $url 7 end] /]" eq [lindex $out 3]}]
        \\lreplace $out 3 3
    , "{Host: foo.example} {Host: bar.example} {Host: a.example, b.example} 1");
}

test "http: a reset in a callback of the body ends the request" {
    try run(
        \\set h "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        \\set stop {apply {{t args} {http::reset $t}}}
        \\foreach {reply opts} [list \
        \\    "${h}Content-Length: 100\r\n\r\nab" [list -progress $stop] \
        \\    "${h}Transfer-Encoding: chunked\r\n\r\n2\r\nab\r\n0\r\n\r\n" [list -progress $stop] \
        \\    "${h}Content-Length: 100\r\n\r\nab" [list -progress {apply {{t args} {http::reset $t; error late}}}] \
        \\    "${h}Content-Length: 100\r\n\r\nab" [list -progress $stop -handler {apply {{s t} {string length [read $s 10]}}}]] {
        \\    set srv [serve $reply]
        \\    lappend out [http::status [http::geturl $url {*}$opts]]
        \\    set t [http::geturl $url {*}$opts -command {apply {{t} {set ::done [http::status $t]}}}]
        \\    vwait ::done
        \\    after 20 {set ::go 1}
        \\    vwait ::go
        \\    lappend out $::done [http::status $t] [http::error $t]
        \\    close $srv
        \\}
        \\# A callback that frees the token.
        \\set srv [serve "${h}Content-Length: 2\r\n\r\nab"]
        \\set free {apply {{t args} {http::cleanup $t}}}
        \\foreach opts [list [list -progress $free] [list -handler {apply {{s t} {http::cleanup $t; return 0}}}]] {
        \\    set t [http::geturl $url {*}$opts]
        \\    lappend out [array exists $t]
        \\}
        \\set t [http::geturl $url -command {apply {{t} {set ::done 1; http::cleanup $t; error late}}}]
        \\vwait ::done
        \\lappend out [array exists $t]
        \\close $srv
        \\set out
    , "reset reset reset {} reset reset reset {} reset {bgerror late} {bgerror late} reset reset {} reset reset reset {} 0 0 0");
}

test "http: the headers of an interim reply do not apply to the real one" {
    try run(
        \\set real "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nab"
        \\foreach h {"Content-Length: 1" "Content-Encoding: gzip" "Transfer-Encoding: chunked" "Content-Type: text/plain; charset=utf-16"} {
        \\    set srv [serve "HTTP/1.1 103 Early Hints\r\n$h\r\n\r\n$real"]
        \\    set t [http::geturl $url -command {set ::done}]
        \\    vwait ::done
        \\    lappend out [http::status $t] [http::ncode $t] [http::data $t]
        \\    close $srv
        \\}
        \\set out
    , "ok 200 ab ok 200 ab ok 200 ab ok 200 ab");
}

test "http: a chunk size that is not a hex number is an error" {
    try run(
        \\foreach size {-1 -2 -5 zz 10000000000000002 0x2 +2 "2 2" {2;ext=1} {2 ; x} 02} {
        \\    set srv [serve "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n$size\r\nab\r\n0\r\n\r\n"]
        \\    set t [http::geturl $url -command {set ::done}]
        \\    vwait ::done
        \\    lappend out [http::status $t] [http::data $t] [string match "bad chunk size*" [lindex [http::error $t] 0]]
        \\    close $srv
        \\}
        \\set out
    , "error {} 1 error {} 1 error {} 1 error {} 1 error {} 1 error {} 1 error {} 1 error {} 1 ok ab 0 ok ab 0 ok ab 0");
}

test "http: a socket with data left over does not serve the next request" {
    try run(
        \\proc accept {s a p} {
        \\    incr ::conns
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got($s) [read $s]
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got($s)] < 0} return
        \\    set ::got($s) ""
        \\    puts -nonewline $s "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nok$::extra"
        \\    flush $s
        \\    if {$::early} {fileevent $s readable {}}
        \\}
        \\proc get {args} {
        \\    set t [http::geturl $::url -keepalive 1 -timeout 3000 {*}$args]
        \\    set r [list [http::status $t] [http::data $t]]
        \\    http::cleanup $t
        \\    return $r
        \\}
        \\# The first request of the second and the third round takes the
        \\# socket of the round before, and the next one opens a new socket.
        \\set srv [listen accept]
        \\foreach {extra early query} [list "" 0 "" "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nevil" 0 "" "" 1 [string repeat x 20000000]] {
        \\    set conns 0
        \\    lappend out [get -query $query]
        \\    set early 0
        \\    set extra ""
        \\    lappend out [get] $conns
        \\}
        \\close $srv
        \\set out
    , "{ok ok} {ok ok} 1 {ok ok} {ok ok} 1 {ok ok} {ok ok} 1");
}

test "http: a body with another length than the Content-Length" {
    try run(
        \\proc accept {s a p} {
        \\    incr ::conns
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\# Answers at the end of the headers, and keeps all the bytes.
        \\proc request {s} {
        \\    set data [read $s]
        \\    append ::all $data
        \\    append ::got($s) $data
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got($s)] < 0} return
        \\    set ::got($s) ""
        \\    after 50 [list reply $s]
        \\}
        \\proc reply {s} {puts -nonewline $s "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"; flush $s}
        \\proc get {args} {
        \\    set t [http::geturl $::url -keepalive 1 -timeout 3000 {*}$args]
        \\    lappend ::out [http::status $t]
        \\    http::cleanup $t
        \\}
        \\# A channel of 10 bytes: tell and seek are not needed with a length.
        \\proc body {} {
        \\    lassign [chan pipe] r w
        \\    puts -nonewline $w 0123456789; close $w
        \\    return $r
        \\}
        \\set conns 0
        \\set all {}
        \\set srv [listen accept]
        \\get -querychannel [body] -headers {Content-Length 100}
        \\get
        \\lappend out $conns
        \\get -query 0123456789 -headers {Content-Length 100}
        \\get
        \\lappend out $conns
        \\# The body stops at the length: its rest is not the next request.
        \\get -query 0123456789 -headers {Content-Length 4}
        \\get
        \\lappend out $conns
        \\close $srv
        \\# An empty body is complete.
        \\set srv [listen accept]
        \\set conns 0
        \\set empty [body]; read $empty
        \\get -querychannel $empty -headers {Content-Length 0}
        \\get
        \\lappend out $conns
        \\close $srv
        \\regexp {Content-Length: 4\r\n.*?\r\n\r\n(.*?)GET / } $all -> sent
        \\lappend out $sent
    , "ok ok 2 ok ok 3 ok ok 3 ok ok 1 0123");
}

test "http: bytes that come after a reply do not answer the next request" {
    try run(
        \\proc accept {s a p} {
        \\    incr ::conns
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got($s) [read $s]
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got($s)] < 0} return
        \\    set ::got($s) ""
        \\    puts -nonewline $s "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nok"
        \\    flush $s
        \\    if {$::late ne ""} {
        \\        # The bytes arrive before the event loop runs again.
        \\        set ::sock $s
        \\    }
        \\}
        \\proc late {} {
        \\    if {$::late eq "close"} {close $::sock} else {
        \\        puts -nonewline $::sock "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nevil"
        \\        flush $::sock
        \\    }
        \\    set ::late ""
        \\    after 50
        \\}
        \\proc get {} {
        \\    set t [http::geturl $::url -keepalive 1 -timeout 3000]
        \\    lappend ::out [http::data $t]
        \\    http::cleanup $t
        \\}
        \\proc end {t} {
        \\    lappend ::out [http::data $t]
        \\    if {$::late ne ""} late
        \\    if {[incr ::n] == 2} {set ::done 1}
        \\}
        \\set srv [listen accept]
        \\foreach mode {bytes close} {
        \\    set conns 0
        \\    set late $mode
        \\    get
        \\    late
        \\    get
        \\    lappend out $conns
        \\    # The second request waits in the queue.
        \\    set late $mode
        \\    set n 0
        \\    http::geturl $url -keepalive 1 -timeout 3000 -command end
        \\    http::geturl $url -keepalive 1 -timeout 3000 -command end
        \\    vwait ::done
        \\    lappend out $conns
        \\}
        \\close $srv
        \\set out
    , "ok ok 2 ok ok 3 ok ok 1 ok ok 2");
}

test "http: a reply with a bad Content-Length or with two of them" {
    try run(
        \\foreach lengths {2 002 {2 2} {2 3} {3 2} +2 0x2 -1 "2 2," {{}} {{2, 3}} 99999999999999999999 010} {
        \\    set h "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        \\    foreach l $lengths {append h "Content-Length: $l\r\n"}
        \\    set srv [serve "$h\r\n0123456789"]
        \\    set t [http::geturl $url -command {set ::done}]
        \\    vwait ::done
        \\    if {[http::status $t] eq "ok"} {lappend out [http::data $t]} else {lappend out [lindex [http::error $t] 0]}
        \\    close $srv
        \\}
        \\lsearch -all -inline -not -exact $out "bad Content-Length in the reply"
    , "01 01 01 0123456789");
}

test "http: unset of a token in a callback frees its socket and its turn" {
    try run(
        \\proc accept {s a p} {
        \\    incr ::conns
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got($s) [read $s]
        \\    if {[eof $s]} {close $s; incr ::closed; return}
        \\    if {[string first \r\n\r\n $::got($s)] < 0} return
        \\    set ::got($s) ""
        \\    puts -nonewline $s "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\n\r\nab"
        \\    flush $s
        \\    after 30 [list rest $s]
        \\}
        \\proc rest {s} {catch {puts -nonewline $s cd; flush $s}}
        \\proc end {t} {lappend ::out [http::status $t] [http::data $t]; set ::done 1}
        \\proc lose {t args} {unset $t}
        \\set srv [listen accept]
        \\foreach keep {1 0} {
        \\    set closed 0
        \\    # One request waits in the queue, and one starts later.
        \\    http::geturl $url -keepalive $keep -progress lose -command end
        \\    http::geturl $url -keepalive $keep -timeout 1000 -command end
        \\    vwait ::done
        \\    http::geturl $url -keepalive $keep -progress lose -command end
        \\    after 15 {set ::go 1}; vwait ::go
        \\    http::geturl $url -keepalive $keep -timeout 1000 -command end
        \\    vwait ::done
        \\    after 60 {set ::go 1}; vwait ::go
        \\    lappend out $closed
        \\}
        \\# The script unsets the token outside a callback.
        \\set t [http::geturl $url -keepalive 1 -command end]
        \\unset $t
        \\http::geturl $url -keepalive 1 -timeout 1000 -command end
        \\vwait ::done
        \\close $srv
        \\set out
    , "ok abcd ok abcd 2 ok abcd ok abcd 4 ok abcd");
}

test "http: cleanup in -command keeps the persistent socket" {
    try run(
        \\proc accept {s a p} {
        \\    incr ::conns
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got($s) [read $s]
        \\    if {[eof $s]} {close $s; incr ::closed; return}
        \\    if {[string first \r\n\r\n $::got($s)] < 0} return
        \\    set ::got($s) ""
        \\    puts -nonewline $s "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n$::head"
        \\    flush $s
        \\}
        \\proc go {} {http::geturl $::url -keepalive $::keep -timeout 1000 -command end {*}$::opts}
        \\# Each reply frees its token and starts the next request.
        \\proc end {t} {
        \\    lappend ::out [http::status $t][http::data $t]
        \\    http::cleanup $t
        \\    if {[incr ::n] == 4} {set ::done 1} else {go}
        \\}
        \\proc handle {s t} {string length [append ::body [read $s 2]]}
        \\set srv [listen accept]
        \\foreach {keep head opts} [list \
        \\    1 "Content-Length: 2\r\n\r\nok" {} \
        \\    1 "Transfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n" {} \
        \\    0 "Content-Length: 2\r\n\r\nok" {} \
        \\    0 "Content-Length: 2\r\n\r\nok" {-handler handle}] {
        \\    lassign {0 0} n conns
        \\    go
        \\    vwait ::done
        \\    lappend out $conns
        \\}
        \\# The script unsets the token before the end of the connection.
        \\after 50 {set ::go 1}; vwait ::go
        \\set closed 0
        \\unset [http::geturl $url -command end]
        \\after 100 {set ::go 1}; vwait ::go
        \\close $srv
        \\lappend out $closed
    , "okok okok okok okok 1 okok okok okok okok 0 okok okok okok okok 4 ok ok ok ok 4 1");
}

test "http: the limits of the headers of a reply" {
    try run(
        \\# Sends HEAD and then PART again and again, up to 4 MB.
        \\proc accept {head part s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    puts -nonewline $s $head
        \\    after 0 [list more $s $part 0]
        \\}
        \\proc more {s part sent} {
        \\    if {$sent > 4000000 || [catch {puts -nonewline $s $part; flush $s}]} {catch {close $s}; return}
        \\    after 1 [list more $s $part [expr {$sent + [string length $part]}]]
        \\}
        \\# No -timeout: 1 MiB of empty lines is 524,288 calls of gets, which
        \\# took more than 20 s on a busy computer. The server ends each
        \\# reply after 4 MB, so a request with no limit ends too, with
        \\# another status or error.
        \\proc get {head part} {
        \\    set srv [listen [list accept $head $part]]
        \\    set t [http::geturl $::url -command {set ::done}]
        \\    vwait ::done
        \\    lappend ::out [http::status $t] [lindex [http::error $t] 0]
        \\    http::cleanup $t
        \\    close $srv
        \\}
        \\set h "HTTP/1.1 200 OK\r\n"
        \\set c "${h}Transfer-Encoding: chunked\r\n\r\n"
        \\get "" [string repeat x 50000]
        \\get "${h}X: " [string repeat x 50000]
        \\get $h [string repeat "X: [string repeat y 996]\r\n" 50]
        \\get "" [string repeat "HTTP/1.1 103 Early Hints\r\nLink: [string repeat y 966]\r\n\r\n" 50]
        \\get "" [string repeat "\r\n" 25000]
        \\get "${c}2;" [string repeat x 50000]
        \\get "${c}0\r\n" [string repeat "X: [string repeat y 996]\r\n" 50]
        \\# The empty lines of a chunked body count. This header ends 500
        \\# bytes below the limit of all lines.
        \\set near "${h}Transfer-Encoding: chunked\r\n[string repeat "X: [string repeat y 59995]\r\n" 17]"
        \\append near "X: [string repeat y [expr {1048576 - 500 - [string length $near] - 7}]]\r\n\r\n"
        \\get $near [string repeat "\r\n" 300]
        \\# Below the limits.
        \\foreach n {65500 70000} {
        \\    set srv [serve "${h}X: [string repeat y $n]\r\nContent-Length: 0\r\n\r\n"]
        \\    set t [http::geturl $url -command {set ::done}]
        \\    vwait ::done
        \\    lappend out [http::status $t]
        \\    close $srv
        \\}
        \\# The one empty line at the end of each chunk does not count.
        \\# A close with the request not read cuts the reply.
        \\proc once {reply s a p} {fconfigure $s -translation binary -blocking 0; fileevent $s readable [list send $reply $s]}
        \\proc send {reply s} {read $s; puts -nonewline $s $reply; close $s}
        \\set srv [listen [list once "$near[string repeat "1\r\nx\r\n" 300]0\r\n\r\n"]]
        \\set t [http::geturl $url -command {set ::done}]
        \\vwait ::done
        \\lappend out [http::status $t] [string length [http::data $t]]
        \\close $srv
        \\set r [list [lsort -unique [lrange $out 0 15]] {*}[lrange $out 16 end]]
    , "{error {header too large}} ok error ok 300");
}

test "http: a letter outside ASCII in the path of a URL" {
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got [read $s]
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got] < 0} return
        \\    puts -nonewline $s "HTTP/1.1 204 No Content\r\n\r\n"
        \\    close $s
        \\}
        \\set srv [listen accept]
        \\foreach {text strict} [list \u00e9 1 \u6f22 1 \u0663 1 \u00a1 1 \u00b2 1 \u2028 1 \u00a1 0 \u6f22 0] {
        \\    set got ""
        \\    if {[catch {http::geturl $url$text?q=$text -timeout 2000 -strict $strict} t]} {lappend out $t; continue}
        \\    regexp { (.*?) } $got -> path
        \\    binary scan $path H* hex
        \\    lappend out $hex
        \\}
        \\close $srv
        \\set out
    , "2fe93f713de9 2f3f3f713d3f 2f3f3f713d3f {Illegal characters in URL path} {Illegal characters in URL path} {Illegal characters in URL path} 2fa13f713da1 2f3f3f713d3f");
}

test "http: a protocol with a tunnel goes through a proxy with CONNECT" {
    try run(
        \\# A proxy that answers CONNECT with a reply of the test, and is the
        \\# server behind the tunnel too.
        \\proc accept {s a p} {
        \\    incr ::conns
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\proc request {s} {
        \\    append ::got($s) [read $s]
        \\    if {[eof $s]} {close $s; return}
        \\    if {[string first \r\n\r\n $::got($s)] < 0} return
        \\    foreach l [split [string map {\r\n \n} $::got($s)] \n] {
        \\        if {[regexp {^(CONNECT|GET|Host|X|.*Authorization)} $l]} {lappend ::seen $l}
        \\    }
        \\    set connect [string match CONNECT* $::got($s)]
        \\    set ::got($s) ""
        \\    if {$connect && $::reply eq ""} {close $s; return}
        \\    puts -nonewline $s [expr {$connect ? $::reply : "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nok"}]
        \\    flush $s
        \\}
        \\proc secure {args} {lappend ::seen [lrange $args end-1 end]; return [{*}$::sockcmd {*}$args]}
        \\proc get {url args} {
        \\    set ::seen {}
        \\    if {[catch {set t [http::geturl $url -timeout 2000 {*}$args]; http::data $t} data]} {set t ""}
        \\    lappend ::out $data
        \\    if {$t ne ""} {lappend ::out $::seen}
        \\}
        \\set sockcmd ::socket
        \\# Tcl 8.6 has no http::register with a tunnel.
        \\set http::urlTypes(secure) {443 secure ::sockcmd 0 1}
        \\set srv [listen accept]
        \\http::config -proxyhost 127.0.0.1 -proxyport [lindex [fconfigure $srv -sockname] 2]
        \\set reply "HTTP/1.1 200 Connection established\r\n\r\n"
        \\set conns 0
        \\# The second request has the tunnel of the first one, and another
        \\# server has a tunnel of its own.
        \\get secure://a.test/x -keepalive 1 -headers {Proxy-Authorization p X 1}
        \\get secure://a.test/y -keepalive 1
        \\get {secure://[::1]:81/z} -keepalive 1
        \\get http://a.test/
        \\lappend out $conns $sockcmd
        \\foreach reply [list "HTTP/1.1 407 No\r\nContent-Length: 4\r\n\r\nevil" "junk\r\n\r\n" "" \
        \\    "HTTP/1.1 200 OK\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nevil" "HTTP/1.1 200 OK\r\nX: [string repeat x 70000]"] {
        \\    get secure://a.test/
        \\}
        \\# The answer is in the token, and its body is not.
        \\set reply "HTTP/1.1 407 No\r\nProxy-Authenticate: Basic\r\n\r\nevil"
        \\set t [http::geturl secure://a.test/ -command {set ::done}]
        \\vwait ::done
        \\lappend out [http::status $t] [http::ncode $t] [http::meta $t] [http::data $t]
        \\# An error of the command of the protocol closes the tunnel.
        \\set reply "HTTP/1.1 200 OK\r\n\r\n"
        \\proc secure {args} {error "no handshake"}
        \\get secure://a.test/
        \\lappend out $sockcmd [array size http::sockOwner]
        \\close $srv
        \\join $out \n
    ,
        \\ok
        \\{CONNECT a.test:443 HTTP/1.1} {Host: a.test:443} {Proxy-Authorization: p} {a.test 443} {GET /x HTTP/1.1} {Host: a.test} {X: 1}
        \\ok
        \\{GET /y HTTP/1.1} {Host: a.test}
        \\ok
        \\{CONNECT [::1]:81 HTTP/1.1} {Host: [::1]:81} {::1 81} {GET /z HTTP/1.1} {Host: [::1]:81}
        \\ok
        \\{GET http://a.test/ HTTP/1.1} {Host: a.test}
        \\3
        \\::socket
        \\the proxy refused the connection to a.test:443: HTTP/1.1 407 No
        \\bad answer of the proxy for a.test:443: junk
        \\the proxy closed the connection before its answer for a.test:443
        \\the proxy closed the connection or sent data after its answer for a.test:443
        \\header too large
        \\error
        \\407
        \\proxy-authenticate Basic
        \\
        \\no handshake
        \\::socket
        \\0
    );
}

test "http: register of Tcl 9.1 with a tunnel" {
    try run(
        \\if {[package present http] eq "2.9.8"} {set r "::sc 0 1 | 1 1 | {} 0 0"} else {
        \\    set a [lrange [http::register p 1 c ::sc 0 1] 2 end]
        \\    set b [list [catch {http::register p 1 c {} 0 1}] [catch {http::register p 1 c v 0 maybe}]]
        \\    http::register p 1 c
        \\    set r "$a | $b | [lrange [http::unregister p] 2 end]"
        \\}
    , "::sc 0 1 | 1 1 | {} 0 0");
}

test "http: a request that waits for a socket always gets its turn (#2614)" {
    // In order: a request from the callback of the request that closed the
    // socket, a reset of the request whose turn it is, a request that
    // fails, and a reset of the request that has the socket. The last line
    // has the marks of `http::Log` for one request.
    try run(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation binary -blocking 0
        \\    fileevent $s readable [list request $s]
        \\}
        \\# A path with "close" ends the socket, and one with "never" gets no reply.
        \\proc request {s} {
        \\    while {[gets $s line] >= 0} {
        \\        if {[string match "GET *" $line]} {set ::path($s) $line}
        \\        if {[string trim $line] ne "" || [string match *never* $::path($s)]} continue
        \\        set close [string match *close* $::path($s)]
        \\        puts -nonewline $s "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nConnection: [lindex {keep-alive close} $close]\r\n\r\nx"
        \\        flush $s
        \\        if {$close} {close $s; return}
        \\    }
        \\    if {[eof $s]} {close $s}
        \\}
        \\proc go {path {ms 3000}} {http::geturl $::url$path -keepalive 1 -timeout $ms -command [list end $path]}
        \\# The requests of `paths`; `then` runs in the callback of a path.
        \\proc end {path t} {
        \\    lappend ::got $path=[http::status $t]
        \\    if {[dict exists $::then $path]} {eval [dict get $::then $path]}
        \\    http::cleanup $t
        \\}
        \\proc round {paths then} {
        \\    set ::got {}
        \\    set ::then $then
        \\    foreach p $paths {set ::t($p) [go {*}$p]}
        \\    set left [expr {[llength $paths] + [string match *go* $then]}]
        \\    while {[llength $::got] < $left} {vwait ::got}
        \\    lappend ::out [join [lsort $::got]]
        \\}
        \\set srv [listen accept]
        \\round {a close b c} {close {go d}}
        \\round {a close b c} {close {http::reset $::t(b)}}
        \\round {a {never 200} b c} {}
        \\round {a never b} {never {} a {after 100 {http::reset $::t(never)}}}
        \\proc http::Log {mark args} {append ::marks " $mark"}
        \\set n [http::geturl ${url}a]
        \\lappend out [regsub -all {\^(.)\d+} $marks {\1}]
        \\# http::init closes the socket that waits for a request.
        \\http::geturl ${url}a -keepalive 1
        \\set n [llength [chan names]]
        \\http::init
        \\lappend out [expr {$n - [llength [chan names]]}]
        \\close $srv
        \\join $out |
    , "a=ok b=ok c=ok close=ok d=ok|a=ok b=reset c=ok close=ok|a=ok b=eof c=eof never=timeout|a=ok b=ok never=reset| A B C D E F|1");
}

test "http: -timeout ends the TLS handshake with a server that never answers (#2646)" {
    try run(
        \\# The server accepts each connection and sends no byte.
        \\set taken {}
        \\set srv [listen {apply {{s a p} {lappend ::taken $s}}}]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set t0 [clock milliseconds]
        \\set t [http::geturl https://127.0.0.1:$port/ -timeout 300]
        \\lappend out [http::status $t] [expr {[clock milliseconds] - $t0 < 3000}]
        \\http::cleanup $t
        \\# With -command the command runs once, with the status timeout.
        \\set t [http::geturl https://127.0.0.1:$port/ -timeout 300 -command {lappend ::done}]
        \\if {![info exists ::done]} {vwait ::done}
        \\lappend out [http::status $t] [llength $::done]
        \\http::cleanup $t
        \\# With no command clock, as in an embedder with no capability
        \\# clock, a request with -timeout still works, and the handshake
        \\# gets the whole -timeout.
        \\rename ::clock ::realClock
        \\set t [http::geturl http://127.0.0.1:$port/ -timeout 300]
        \\lappend out [http::status $t]
        \\http::cleanup $t
        \\set t [http::geturl https://127.0.0.1:$port/ -timeout 300]
        \\lappend out [http::status $t] [expr {[realClock milliseconds] - $t0 < 6000}]
        \\http::cleanup $t
        \\rename ::realClock ::clock
        \\foreach s $taken {close $s}
        \\close $srv
        \\join $out " "
    , "timeout 1 timeout 1 timeout timeout 1");
}

test "http: a reply with a coding and no body is no error" {
    try run(
        \\set h "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n"
        \\foreach {reply opts} [list "${h}Content-Length: 1234\r\n\r\n" {-validate 1} "${h}Content-Length: 0\r\n\r\n" {} \
        \\        "HTTP/1.1 304 Not Modified\r\nContent-Encoding: gzip\r\n\r\n" {} "${h}Content-Length: 3\r\n\r\nabc" {}] {
        \\    set srv [serve $reply]
        \\    set t [http::geturl $url {*}$opts -command {set ::done}]
        \\    vwait ::done
        \\    close $srv
        \\    lappend out [http::status $t] [http::ncode $t] [lindex [http::error $t] 0]
        \\}
        \\set out
    , "ok 200 {} ok 200 {} ok 304 {} error 200 {data error}");
}

/// A port of 127.0.0.1 whose queue of connections is full, and nobody
/// takes one from it. The system drops the next connect with no answer, so
/// it is as an address that drops each packet, with no network.
const FullPort = struct {
    fds: [64]tcl.sys.Fd = undefined,
    n: usize = 0,
    port: u16 = 0,

    fn open(f: *FullPort) !void {
        const sys = tcl.sys;
        const backlog = sys.listen_backlog;
        sys.listen_backlog = 0;
        defer sys.listen_backlog = backlog;
        var addr: sys.Addr = .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) };
        f.fds[0] = switch (sys.listenAt(addr, false)) {
            .fd => |fd| fd,
            .err => return error.SkipZigTest,
        };
        f.n = 1;
        errdefer f.close();
        addr.port = sys.sockName(f.fds[0]).?.port;
        f.port = addr.port;
        while (f.n < f.fds.len) {
            f.fds[f.n] = switch (sys.connectTo(addr, null, false)) {
                .fd => |fd| fd,
                .err => return error.SkipZigTest,
            };
            f.n += 1;
            var w = [_]sys.Want{.{ .fd = f.fds[f.n - 1], .write = true }};
            sys.poll(std.testing.allocator, &w, 100);
            if (!w[0].can_write) return;
            // Windows refuses a connect to a full queue.
            if (sys.connectError(w[0].fd) != null) return error.SkipZigTest;
        }
        return error.SkipZigTest;
    }

    fn close(f: *FullPort) void {
        for (f.fds[0..f.n]) |fd| tcl.sys.close(fd);
    }
};

test "http: -timeout ends a connect that gets no answer, and timers run in that time (#2646)" {
    var full: FullPort = .{};
    try full.open();
    defer full.close();
    const gpa = std.testing.allocator;
    var buf: [32]u8 = undefined;
    const set = try std.fmt.bufPrint(&buf, "set port {d}\n", .{full.port});
    const script = try std.mem.concat(gpa, u8, &.{
        set,
        \\proc tick {} {incr ::ticks; after 20 tick}
        \\tick
        \\set t0 [clock milliseconds]
        \\foreach proto {http https} {
        \\    foreach o {{} {-command {lappend ::done}}} {
        \\        set ::ticks 0
        \\        set t [http::geturl $proto://127.0.0.1:$port/ -timeout 300 {*}$o]
        \\        if {$o ne ""} {vwait ::done}
        \\        lappend out [http::status $t] [expr {$::ticks > 2}]
        \\        http::cleanup $t
        \\    }
        \\}
        \\lappend out [llength $done]
        \\# The command that http does not use for this has the limit too.
        \\package require ztcl::tls
        \\set r [catch {ztcl::tls socket -verify 0 -timeout 200 127.0.0.1 $port} m o]
        \\lappend out $r [dict get $o -errorcode] $m
        \\lappend out [expr {[clock milliseconds] - $t0 < 6000}] [llength [chan names sock*]]
        \\# With no command clock.
        \\rename ::clock ::realClock
        \\foreach proto {http https} {
        \\    set t [http::geturl $proto://127.0.0.1:$port/ -timeout 300]
        \\    lappend out [http::status $t]
        \\    http::cleanup $t
        \\}
        \\rename ::realClock ::clock
        \\set out
    });
    defer gpa.free(script);
    try run(script, "timeout 1 timeout 1 timeout 1 timeout 1 2 1 {ZTCL TLS TIMEOUT} {couldn't open socket: the connection timed out after 200 ms} 1 0 timeout timeout");
}

test "http: -timeout ends a reply that comes with no pause" {
    // The client never reads all the chunks that wait, so the read loop
    // does not come back to the event loop, and the timer cannot run.
    for (versions) |version| {
        var f: testkit.Flood = .{ .head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n", .part = "1\r\nx\r\n" };
        const port = try f.start();
        defer f.stop();
        var buf: [512]u8 = undefined;
        try runIn(version, try std.fmt.bufPrint(&buf,
            \\set t0 [clock milliseconds]
            \\set t [http::geturl http://127.0.0.1:{d}/ -timeout 300 -command {{set ::done}}]
            \\vwait ::done
            \\list [http::status $t] [expr {{[clock milliseconds] - $t0 < 4000}}]
        , .{port}), "timeout 1");
    }
}

test "http: openLimit ends the TLS handshake, with -timeout and without" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    try run(
        \\# The system completes the connect, and no one answers the handshake.
        \\proc quiet {s a p} {lappend ::keep $s}
        \\set srv [listen quiet]
        \\set url [string map {http: https:} $url]
        \\set t0 [clock milliseconds]
        \\set http::openLimit 100
        \\foreach o {{} {-command {set ::done}} {-timeout 60000}} {
        \\    set t [http::geturl $url {*}$o]
        \\    if {[http::status $t] eq ""} {vwait ::done}
        \\    lappend out [http::status $t]
        \\    http::cleanup $t
        \\}
        \\# The -timeout is the limit when it is less.
        \\set http::openLimit 60000
        \\set t [http::geturl $url -timeout 100]
        \\lappend out [http::status $t]
        \\http::cleanup $t
        \\set http::openLimit 0
        \\lappend out [expr {[clock milliseconds] - $t0 < 10000}]
    , "timeout timeout timeout timeout 1");
}
