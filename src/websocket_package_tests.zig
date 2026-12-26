//! Tests of the package `ztcl::websocket` (`lib/websocket.tcl`,
//! ztcl#1676) on loopback. A client and a server of the package talk
//! in one interpreter: each `connect` and `recv` waits in the event
//! loop, and that loop runs the server. A server of raw frames has the
//! handshake of its own, then sends the bytes that a test gives it, so
//! the tests reach the frames that the package never makes: fragments,
//! a masked frame from a server, and a frame over the limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const modules = @import("modules.zig");
const Cap = tcl.interp.Capability;

fn now(_: ?*anyopaque) i64 {
    return tcl.proc.nowMs() * 1000;
}

fn sleep(_: ?*anyopaque, micros: i64) void {
    tcl.proc.sleepMs(@intCast(@max(1, @divFloor(micros, 1000))));
}

fn setup(it: *tcl.Interp, caps: u64) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try it.allow(caps);
    // The event loop and the clock run in real time: the sockets are real,
    // and a poll of them waits in real time.
    it.hosts.event = .{ .now = now, .sleep = sleep };
    it.hosts.clock = .{ .now = now };
}

const all_caps = @backingInt(Cap.package) | @backingInt(Cap.socket) | @backingInt(Cap.channels) |
    @backingInt(Cap.event) | @backingInt(Cap.clock);

fn eval(it: *tcl.Interp, s: []const u8) ![]const u8 {
    const v = it.eval(s) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    return it.str(v);
}

/// The Tcl code of a server of raw frames. `rawsrv SCRIPT ?bad?` listens
/// on 127.0.0.1, does the handshake (with a wrong accept key when bad
/// is 1), and calls SCRIPT with the channel. It sets `port`.
const prelude =
    \\package require ztcl::websocket
    \\proc rawsrv {script {bad 0}} {
    \\    set ::rawscript $script; set ::rawbad $bad
    \\    set s [socket -server rawacc -myaddr 127.0.0.1 0]
    \\    set ::port [lindex [fconfigure $s -sockname] 2]
    \\    return $s
    \\}
    \\proc rawacc {ch a p} {
    \\    fconfigure $ch -translation crlf -blocking 0
    \\    set ::hd($ch) {}
    \\    fileevent $ch readable [list rawhead $ch]
    \\}
    \\proc rawhead {ch} {
    \\    while {[gets $ch line] >= 0} {
    \\        if {$line eq ""} {rawreply $ch; return}
    \\        lappend ::hd($ch) $line
    \\    }
    \\    if {[eof $ch]} {close $ch}
    \\}
    \\proc rawreply {ch} {
    \\    fileevent $ch readable {}
    \\    foreach l $::hd($ch) {if {[regexp -nocase {^Sec-WebSocket-Key: (.*)$} $l - k]} break}
    \\    lappend ::keys $k
    \\    set acc [binary encode base64 [ztcl::crypto hash sha1 ${k}258EAFA5-E914-47DA-95CA-C5AB0DC85B11]]
    \\    if {$::rawbad} {set acc AAAA$acc}
    \\    fconfigure $ch -translation binary
    \\    puts -nonewline $ch "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $acc\r\n\r\n"
    \\    flush $ch
    \\    {*}$::rawscript $ch
    \\}
    \\proc raw {ch args} {puts -nonewline $ch [binary format {*}$args]; flush $ch}
    \\
;

/// Tcl code for a test that moves much data. `recv` gives up after 10 s and
/// `close` after 1 s, and a busy computer needs longer for the work between.
/// Here a timer gives up only when no connection read its socket since the
/// timer started. A pass of the event loop runs the ready sockets before the
/// timers, so data that waits always counts first.
const patient =
    \\set reads 0
    \\trace add execution ::ztcl::websocket::Readable enter {apply {args {incr ::reads}}}
    \\proc take {tok} {
    \\    while 1 {
    \\        set n $::reads
    \\        if {![catch {ztcl::websocket recv $tok} m o]} {return $m}
    \\        if {$::reads == $n || [dict get $o -errorcode] ne "ZTCL WEBSOCKET TIMEOUT"} {return -options $o $m}
    \\    }
    \\}
    \\proc ::ztcl::websocket::after {ms args} {
    \\    if {$ms ne "1000"} {return [::after $ms {*}$args]}
    \\    return [::after 1000 [list ::again $::reads {*}$args]]
    \\}
    \\proc again {n script} {
    \\    if {![info exists [lindex $script 1]]} return
    \\    if {$::reads == $n} {uplevel #0 $script} else {::after 1000 [list ::again $::reads $script]}
    \\}
    \\# Waits until the queue of TOK stops the reader, or has N messages. It
    \\# gives up when no socket was read for 10 s: a message was lost then.
    \\proc full {tok n} {
    \\    upvar #0 $tok s
    \\    while {!$s(paused) && [llength $s(queue)] < $n} {
    \\        set ::late 0; set seen $::reads
    \\        set id [::after 10000 [list wake $tok]]
    \\        vwait ${tok}(queue)
    \\        ::after cancel $id
    \\        if {$::late && $::reads == $seen} {error "no message came for 10 s"}
    \\    }
    \\    if {!$s(paused)} {error "the reader did not stop"}
    \\}
    \\proc wake {tok} {upvar #0 $tok s; set ::late 1; set s(queue) $s(queue)}
    \\
;

fn run(script: []const u8, expect: []const u8) !void {
    if (modules.find("ztcl::crypto") == null or modules.find("ztcl::json") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, all_caps);
    defer it.deinit();
    const full = try std.mem.concat(std.testing.allocator, u8, &.{ prelude, script });
    defer std.testing.allocator.free(full);
    try std.testing.expectEqualStrings(expect, try eval(&it, full));
}

test "websocket: text, 16-bit and 64-bit lengths, ping, and close codes" {
    try run(
        \\proc echo {tok} {ztcl::websocket onmessage $tok reply}
        \\proc reply {tok type data} {
        \\    if {$type eq "close"} {set ::srvclose $data; return}
        \\    if {$data eq "bye"} {ztcl::websocket close $tok 4001 why; return}
        \\    ztcl::websocket send $tok $type $data
        \\}
        \\set srv [ztcl::websocket server 0 echo]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/x]
        \\set out {}
        \\ztcl::websocket send $c "héllo €"
        \\lappend out [ztcl::websocket recv $c]
        \\set mid [string repeat x 200]
        \\ztcl::websocket send $c $mid
        \\lassign [ztcl::websocket recv $c] t d
        \\lappend out $t [string length $d] [expr {$d eq $mid}]
        \\set big [string repeat \x01\xff\x80\x00 20000]
        \\ztcl::websocket send $c binary $big
        \\lassign [ztcl::websocket recv $c] t d
        \\lappend out $t [string length $d] [expr {$d eq $big}]
        \\ztcl::websocket ping $c hi
        \\lappend out [catch {ztcl::websocket recv $c -timeout 100} m] $m
        \\lappend out [lindex [ztcl::websocket state $c] 0]
        \\ztcl::websocket send $c bye
        \\lappend out [ztcl::websocket recv $c]
        \\lappend out [ztcl::websocket state $c]
        \\lappend out [catch {ztcl::websocket send $c x} m o] $m [dict get $o -errorcode]
        \\ztcl::websocket close $c
        \\set c2 [ztcl::websocket connect ws://127.0.0.1:$port/y]
        \\ztcl::websocket close $c2 1000
        \\after 200 {set ::done 1}; vwait ::done
        \\lappend out $::srvclose [catch {ztcl::websocket state $c2} m] [string map [list $c2 TOK] $m]
        \\close $srv
        \\set out
    ,
        "{text {héllo €}} text 200 1 binary 80000 1 1 {no message in 100 ms} open " ++
            "{close {4001 why}} {closed 4001 why} 1 {the connection is closed: 4001 why} {ZTCL WEBSOCKET CLOSED} " ++
            "{1000 {}} 1 {no connection \"TOK\"}",
    );
}

test "websocket: a fragmented message with a ping inside" {
    try run(
        \\set srv [rawsrv {apply {{ch} {
        \\    raw $ch ccu 0x01 3
        \\    puts -nonewline $ch hel
        \\    raw $ch cc 0x89 0
        \\    raw $ch cc 0x00 2
        \\    puts -nonewline $ch lo
        \\    raw $ch cc 0x80 1
        \\    puts -nonewline $ch !
        \\    flush $ch
        \\}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\set m [ztcl::websocket recv $c]
        \\ztcl::websocket close $c
        \\close $srv
        \\set m
    , "text hello!");
}

test "websocket: a frame over the limit closes with 1009" {
    try run(
        \\set srv [rawsrv {apply {{ch} {
        \\    raw $ch ccS 0x82 126 200
        \\    puts -nonewline $ch [string repeat a 200]
        \\    flush $ch
        \\}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/ -maxframe 100]
        \\set m [ztcl::websocket recv $c]
        \\set st [ztcl::websocket state $c]
        \\close $srv
        \\list [lindex $m 0] [lindex $m 1 0] [lindex $st 0 0] [lindex $st 1]
    , "close 1009 closed 1009");
}

test "websocket: a frame over the limit gives no background error" {
    try run(
        \\set ::bg {}
        \\proc bgerror {m} {lappend ::bg $m}
        \\set srv [rawsrv {apply {{ch} {
        \\    raw $ch ccS 0x82 126 200
        \\    puts -nonewline $ch [string repeat a 200]
        \\    flush $ch
        \\}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/ -maxframe 100]
        \\set m [ztcl::websocket recv $c]
        \\after 20 {set ::w 1}
        \\vwait ::w
        \\close $srv
        \\list [lindex $m 0] $::bg
    , "close {}");
}

test "websocket: a message over the limit closes with 1009" {
    try run(
        \\set srv [rawsrv {apply {{ch} {
        \\    raw $ch cc 0x01 8
        \\    puts -nonewline $ch aaaaaaaa
        \\    raw $ch cc 0x80 8
        \\    puts -nonewline $ch aaaaaaaa
        \\    flush $ch
        \\}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/ -maxmessage 10]
        \\set m [ztcl::websocket recv $c]
        \\close $srv
        \\list [lindex $m 0] [lindex $m 1 0]
    , "close 1009");
}

test "websocket: a masked frame from a server closes with 1002" {
    try run(
        \\set srv [rawsrv {apply {{ch} {
        \\    raw $ch cc 0x81 0x81
        \\    raw $ch cccc 1 2 3 4
        \\    raw $ch c 0x60
        \\    flush $ch
        \\}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\set m [ztcl::websocket recv $c]
        \\close $srv
        \\list [lindex $m 0] [lindex $m 1 0] [lindex $m 1 1]
    , "close 1002 {a server sent a masked frame}");
}

test "websocket: a frame with no mask from a client closes with 1002" {
    try run(
        \\proc echo {tok} {set ::tok $tok}
        \\set srv [ztcl::websocket server 0 echo]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set s [socket 127.0.0.1 $port]
        \\fconfigure $s -translation binary -blocking 0
        \\puts -nonewline $s "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: WebSocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
        \\flush $s
        \\after 200 {set ::go 1}; vwait ::go
        \\set head [read $s]
        \\raw $s ccu 0x81 1
        \\puts -nonewline $s a
        \\flush $s
        \\set m [ztcl::websocket recv $::tok]
        \\close $s; close $srv
        \\list [regexp {Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK\+xOo=} $head] [lindex $m 0] [lindex $m 1 0]
    , "1 close 1002");
}

test "websocket: the server answers a request with no upgrade with 400" {
    try run(
        \\proc echo {tok} {}
        \\set srv [ztcl::websocket server 0 echo]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set s [socket 127.0.0.1 $port]
        \\fconfigure $s -translation binary
        \\puts -nonewline $s "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
        \\flush $s
        \\after 200 {set ::go 1}; vwait ::go
        \\set l [gets $s]
        \\close $s; close $srv
        \\string trim $l
    , "HTTP/1.1 400 Bad Request");
}

test "websocket: accept takes over a socket of an HTTP server of the script (#2462)" {
    try run(
        \\proc http {sock addr port} {
        \\    fconfigure $sock -translation crlf
        \\    set path [lindex [gets $sock] 1]
        \\    set h {}
        \\    while {[gets $sock l] > 0} {regexp {^([^:]+):\s*(.*)$} $l -> k v; lappend h $k $v}
        \\    if {$path ne "/chat"} {
        \\        puts $sock "HTTP/1.1 404 Not Found\nContent-Length: 0\n"; close $sock; return
        \\    }
        \\    ztcl::websocket accept $sock $h -onmessage [list apply {{tok type data} {
        \\        if {$type ne "close"} {ztcl::websocket send $tok $type "echo:$data"}
        \\    }}]
        \\}
        \\set srv [socket -server http -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/chat]
        \\ztcl::websocket send $c hello
        \\set got [ztcl::websocket recv $c -timeout 5000]
        \\ztcl::websocket close $c
        \\set nf [catch {ztcl::websocket connect ws://127.0.0.1:$port/other -timeout 5000} m]
        \\set s [socket 127.0.0.1 $port]
        \\set bad [list [catch {ztcl::websocket accept $s {Host x}} m o] [dict get $o -errorcode] [expr {$s in [chan names]}]]
        \\close $s; close $srv
        \\list $got $nf $bad
    , "{text echo:hello} 1 {1 {ZTCL WEBSOCKET HANDSHAKE} 1}");
}

test "websocket: -origin refuses a page of another site with 403" {
    try run(
        \\proc ok {tok} {lappend ::seen $tok}
        \\proc try {script} {
        \\    set r [catch {uplevel 1 $script} m]
        \\    list $r [regsub {ws://[^ ]*/} $m URL/]
        \\}
        \\set srv [ztcl::websocket server 0 ok -origin {https://good.example http://localhost:8765}]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set u ws://127.0.0.1:$port/
        \\set out {}
        \\lappend out [try {ztcl::websocket close [ztcl::websocket connect $u -headers {Origin https://good.example}]}]
        \\lappend out [try {ztcl::websocket close [ztcl::websocket connect $u -headers {Origin HTTP://LOCALHOST:8765}]}]
        \\lappend out [try {ztcl::websocket close [ztcl::websocket connect $u]}]
        \\lappend out [try {ztcl::websocket connect $u -headers {Origin https://evil.example}}]
        \\lappend out [try {ztcl::websocket connect $u -headers {Origin null}}]
        \\close $srv
        \\proc http {sock addr port} {
        \\    fconfigure $sock -translation crlf
        \\    gets $sock
        \\    set h {}
        \\    while {[gets $sock l] > 0} {regexp {^([^:]+):\s*(.*)$} $l -> k v; lappend h $k $v}
        \\    if {[catch {ztcl::websocket accept $sock $h -origin https://good.example} m o]} {
        \\        set ::acc [list [dict get $o -errorcode] [expr {$sock in [chan names]}]]
        \\    }
        \\}
        \\set srv [socket -server http -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\lappend out [try {ztcl::websocket connect ws://127.0.0.1:$port/ -headers {Origin https://evil.example}}]
        \\lappend out $::acc
        \\close $srv
        \\join $out \n
    ,
        "0 {}\n0 {}\n0 {}\n" ++
            "1 {the handshake of URL/: the server answered \"HTTP/1.1 403 Forbidden\"}\n" ++
            "1 {the handshake of URL/: the server answered \"HTTP/1.1 403 Forbidden\"}\n" ++
            "1 {the handshake of URL/: the server answered \"HTTP/1.1 403 Forbidden\"}\n" ++
            "{ZTCL WEBSOCKET ORIGIN} 0",
    );
}

test "websocket: a control character in the URL or a header is an error" {
    try run(
        \\proc try {script} {
        \\    set r [catch {uplevel 1 $script} m o]
        \\    list $r [dict get $o -errorcode] $m
        \\}
        \\set srv [rawsrv {apply {{ch} {}}}]
        \\set u ws://127.0.0.1:$port
        \\set out {}
        \\lappend out [try {ztcl::websocket connect "$u/\nX-Injected: yes\n\nGET /smuggled"}]
        \\lappend out [try {ztcl::websocket connect "$u/a\rb"}]
        \\lappend out [try {ztcl::websocket connect "$u/a\x00b"}]
        \\lappend out [try {ztcl::websocket connect "ws://127.0.0.1\n:$port/"}]
        \\lappend out [try {ztcl::websocket connect $u/ -headers [list X "a\r\nY: b"]}]
        \\lappend out [try {ztcl::websocket connect $u/ -headers [list "X\nY" a]}]
        \\close $srv
        \\join $out \n
    ,
        "1 {ZTCL WEBSOCKET URL} {bad URL: it has a control character}\n" ++
            "1 {ZTCL WEBSOCKET URL} {bad URL: it has a control character}\n" ++
            "1 {ZTCL WEBSOCKET URL} {bad URL: it has a control character}\n" ++
            "1 {ZTCL WEBSOCKET URL} {bad URL: it has a control character}\n" ++
            "1 {ZTCL WEBSOCKET OPTION} {bad header \"X\": a name or a value has a control character}\n" ++
            "1 {ZTCL WEBSOCKET OPTION} {bad header \"X\\nY\": a name or a value has a control character}",
    );
}

test "websocket: a bad Sec-WebSocket-Accept is a handshake error" {
    try run(
        \\set srv [rawsrv {apply {{ch} {}}} 1]
        \\set r [catch {ztcl::websocket connect ws://127.0.0.1:$port/} m o]
        \\close $srv
        \\list $r [string map [list $port PORT] $m] [dict get $o -errorcode]
    , "1 {the handshake of ws://127.0.0.1:PORT/: a wrong Sec-WebSocket-Accept} {ZTCL WEBSOCKET HANDSHAKE}");
}

test "websocket: timeouts of connect and recv" {
    try run(
        \\set mute [socket -server {apply {{ch a p} {}}} -myaddr 127.0.0.1 0]
        \\set mport [lindex [fconfigure $mute -sockname] 2]
        \\set r1 [catch {ztcl::websocket connect ws://127.0.0.1:$mport/ -timeout 200} m1 o1]
        \\set srv [rawsrv {apply {{ch} {}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\set r2 [catch {ztcl::websocket recv $c -timeout 100} m2 o2]
        \\ztcl::websocket close $c
        \\close $srv; close $mute
        \\list $r1 [dict get $o1 -errorcode] $r2 [dict get $o2 -errorcode] $m2
    , "1 {ZTCL WEBSOCKET TIMEOUT} 1 {ZTCL WEBSOCKET TIMEOUT} {no message in 100 ms}");
}

test "websocket: the handshake key and the frame mask are unpredictable" {
    try run(
        \\set ::keys {}
        \\set srv [rawsrv {apply {{ch} {}}}]
        \\set a [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\set b [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\lassign $::keys k1 k2
        \\set f1 [ztcl::websocket::Frame 1 hello 1]
        \\set f2 [ztcl::websocket::Frame 1 hello 1]
        \\ztcl::websocket close $a
        \\ztcl::websocket close $b
        \\close $srv
        \\list [expr {$k1 ne $k2}] [string length [binary decode base64 $k1]] [expr {$f1 ne $f2}]
    ,
        "1 16 1",
    );
}

test "websocket: bad options, URLs, and tokens" {
    try run(
        \\proc try {script} {
        \\    set r [catch {uplevel 1 $script} m o]
        \\    list $r [dict get $o -errorcode] $m
        \\}
        \\set out {}
        \\lappend out [try {ztcl::websocket connect ws://127.0.0.1:1/ -bogus 1}]
        \\lappend out [try {ztcl::websocket connect http://127.0.0.1/}]
        \\lappend out [try {ztcl::websocket connect ws://127.0.0.1:1/ -timeout}]
        \\lappend out [try {ztcl::websocket server 0 x -bogus 1}]
        \\lappend out [try {ztcl::websocket send nosuch hi}]
        \\lappend out [try {ztcl::websocket recv nosuch}]
        \\lappend out [try {ztcl::websocket state nosuch}]
        \\lappend out [try {ztcl::websocket close nosuch}]
        \\lappend out [try {ztcl::websocket ping nosuch}]
        \\lappend out [try {ztcl::websocket onmessage nosuch}]
        \\lappend out [try {ztcl::websocket onmessage nosuch a b}]
        \\lappend out [try {ztcl::websocket nosuch}]
        \\set srv [rawsrv {apply {{ch} {}}}]
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\lappend out [try {ztcl::websocket send $c}]
        \\lappend out [try {ztcl::websocket send $c number 1}]
        \\lappend out [try {ztcl::websocket send $c a b c}]
        \\lappend out [try {ztcl::websocket recv $c -bogus 1}]
        \\ztcl::websocket onmessage $c {apply {{args} {}}}
        \\lappend out [try {ztcl::websocket recv $c}]
        \\ztcl::websocket close $c
        \\close $srv
        \\join $out \n
    ,
        "1 {ZTCL WEBSOCKET OPTION} {bad option \"-bogus\": must be -timeout, -headers, -maxframe, -maxmessage, -onmessage}\n" ++
            "1 {ZTCL WEBSOCKET URL} {bad URL \"http://127.0.0.1/\": must be ws://HOST?:PORT?/PATH or wss://...}\n" ++
            "1 {ZTCL WEBSOCKET OPTION} {missing value for option \"-timeout\"}\n" ++
            "1 {ZTCL WEBSOCKET OPTION} {bad option \"-bogus\": must be -host, -maxframe, -maxmessage, -onmessage, -timeout, -origin}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {ZTCL WEBSOCKET TOKEN} {no connection \"nosuch\"}\n" ++
            "1 {TCL LOOKUP SUBCOMMAND nosuch} {unknown or ambiguous subcommand \"nosuch\": must be accept, close, connect, onmessage, ping, recv, send, server, or state}\n" ++
            "1 {TCL WRONGARGS} {wrong # args: should be \"ztcl::websocket send token ?text|binary? data\"}\n" ++
            "1 {ZTCL WEBSOCKET TYPE} {bad type \"number\": must be text or binary}\n" ++
            "1 {TCL WRONGARGS} {wrong # args: should be \"ztcl::websocket send token ?text|binary? data\"}\n" ++
            "1 {ZTCL WEBSOCKET OPTION} {bad option \"-bogus\": must be -timeout}\n" ++
            "1 {ZTCL WEBSOCKET MODE} {the connection has -onmessage}",
    );
}

test "websocket: the package is absent without the capabilities" {
    if (modules.find("ztcl::crypto") == null) return error.SkipZigTest;
    const sets = [_]u32{
        0,
        @backingInt(Cap.package),
        @backingInt(Cap.package) | @backingInt(Cap.channels) | @backingInt(Cap.event) | @backingInt(Cap.clock),
        @backingInt(Cap.package) | @backingInt(Cap.socket) | @backingInt(Cap.channels) | @backingInt(Cap.clock),
    };
    for (sets) |caps| {
        var it: tcl.Interp = undefined;
        try setup(&it, caps);
        defer it.deinit();
        try std.testing.expectEqualStrings("1", try eval(&it, "catch {package require ztcl::websocket}"));
        try std.testing.expectEqualStrings("1", try eval(&it, "catch {package require ztcl::cdp}"));
        try std.testing.expectEqualStrings("0", try eval(&it, "llength [info commands ztcl::websocket]"));
    }
}

test "websocket: text or a close reason with bad UTF-8 closes with 1007" {
    try run(
        \\proc wait {ms} {after $ms {set ::go 1}; vwait ::go}
        \\proc got {tok type data} {lappend ::out $type $data; set ::tok $tok}
        \\# Sends FRAMES, a list of opcodes and payloads, with a mask of zeros.
        \\proc client {frames} {
        \\    set ch [socket 127.0.0.1 $::port]
        \\    fconfigure $ch -translation binary -blocking 0
        \\    puts -nonewline $ch "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
        \\    flush $ch
        \\    wait 50
        \\    read $ch
        \\    foreach {op data} $frames {
        \\        puts -nonewline $ch [binary format ccI [expr {0x80 | $op}] [expr {0x80 | [string length $data]}] 0]$data
        \\    }
        \\    flush $ch
        \\    wait 50
        \\    binary scan [read $ch] @2Su code
        \\    read $ch
        \\    lappend ::out $code [eof $ch] [lindex [ztcl::websocket state $::tok] 0]
        \\    close $ch
        \\    ztcl::websocket close $::tok
        \\}
        \\
        \\set srv [ztcl::websocket server 0 list -onmessage got]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\client [list 1 ok 1 \xff 1 after]
        \\client [list 8 \x03\xe8\xff]
        \\client [list 8 \x03\xe8h\xc3\xa9]
        \\close $srv
        \\set out
    , "text ok close {1007 {a text message is not valid UTF-8}} 1007 1 closed close {1007 {the close reason is not valid UTF-8}} 1007 1 closed close {1000 hé} 1000 1 closed");
}

test "websocket: a silent client does not hold the event loop" {
    try run(
        \\set srv [ztcl::websocket server 0 list -timeout 600]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set mute [socket 127.0.0.1 $port]
        \\set t0 [clock milliseconds]
        \\after 100 {set ::go 1}
        \\vwait ::go
        \\set held [expr {[clock milliseconds] - $t0 > 500}]
        \\# The server still serves other clients, and drops the silent one.
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/]
        \\ztcl::websocket close $c
        \\after 1000 {set ::go 2}
        \\vwait ::go
        \\fconfigure $mute -blocking 0
        \\read $mute
        \\set out [list $held [eof $mute]]
        \\close $mute
        \\close $srv
        \\# A line of more than 65,536 bytes ends the handshake of a server,
        \\# with or without an end of the line.
        \\set srv [ztcl::websocket server 0 list -timeout 5000]
        \\foreach end {"" "\r\n"} {
        \\    set mute [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        \\    fconfigure $mute -blocking 0 -translation binary
        \\    puts -nonewline $mute [string repeat x 70000]$end
        \\    catch {flush $mute}
        \\    after 500 {set ::go 3}
        \\    vwait ::go
        \\    lappend out [expr {[catch {read $mute}] || [eof $mute]}]
        \\    catch {close $mute}
        \\}
        \\close $srv
        \\# The same for a client.
        \\proc long {end s a p} {
        \\    fconfigure $s -blocking 0 -translation binary
        \\    puts -nonewline $s [string repeat x 70000]$end
        \\    catch {flush $s}
        \\}
        \\foreach end {"" "\r\n"} {
        \\    set srv [socket -server [list long $end] -myaddr 127.0.0.1 0]
        \\    catch {ztcl::websocket connect ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/ -timeout 2000} m o
        \\    lappend out [string match "*a header line is too long" $m] [lindex [dict get $o -errorcode] 2]
        \\    close $srv
        \\}
        \\set out
    , "0 1 1 1 1 HANDSHAKE 1 HANDSHAKE");
}

test "websocket: no message comes for a token after close" {
    try run(
        \\proc bgerror {m} {lappend ::out "bgerror $m"}
        \\proc wait {ms} {after $ms {set ::go 1}; vwait ::go}
        \\proc client {tok type data} {if {$type eq "close"} {ztcl::websocket close $tok}}
        \\proc server {tok type data} {
        \\    lappend ::out $type $data
        \\    if {$data eq "bye" || $type eq "close"} {ztcl::websocket close $tok}
        \\}
        \\set srv [ztcl::websocket server 0 list -onmessage server]
        \\set url ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/
        \\set out {}
        \\set c [ztcl::websocket connect $url -onmessage client]
        \\ztcl::websocket close $c
        \\wait 50
        \\set c [ztcl::websocket connect $url -onmessage client]
        \\foreach m {a bye more more} {ztcl::websocket send $c $m}
        \\wait 1200
        \\close $srv
        \\set out
    , "close {1000 {}} text a text bye");
}

test "websocket: a frame that breaks the rules of RFC 6455 closes with 1002" {
    try run(
        \\proc wait {ms} {after $ms {set ::go 1}; vwait ::go}
        \\proc got {tok type data} {lappend ::out $type $data}
        \\# Sends FRAMES, a list of first bytes and payloads, with a mask of zeros.
        \\proc client {frames} {
        \\    set ch [socket 127.0.0.1 $::port]
        \\    fconfigure $ch -translation binary -blocking 0
        \\    puts -nonewline $ch "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
        \\    flush $ch
        \\    wait 50
        \\    read $ch
        \\    foreach {b data} $frames {
        \\        set n [string length $data]
        \\        if {$n < 126} {set head [binary format cc $b [expr {0x80 | $n}]]} else {set head [binary format ccS $b 0xfe $n]}
        \\        puts -nonewline $ch $head[binary format I 0]$data
        \\    }
        \\    flush $ch
        \\    wait 50
        \\    close $ch
        \\    wait 20
        \\}
        \\set srv [ztcl::websocket server 0 list -onmessage got]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\client [list 0x89 [string repeat p 126]]
        \\client [list 0x09 p 0x80 q]
        \\client [list 0xc1 x]
        \\client [list 0x01 a 0x81 b]
        \\client [list 0x01 a 0x8a pong 0x89 ping 0x80 b]
        \\close $srv
        \\set out
    , "close {1002 {a control frame is a fragment or has more than 125 bytes}} close {1002 {a control frame is a fragment or has more than 125 bytes}} close {1002 {a frame has a reserved bit}} close {1002 {a new message starts before the end of a fragmented one}} text ab close {1006 {the connection ended with no close frame}}");
}

test "websocket: close of a token that recv or close waits for" {
    try run(
        \\proc bgerror {m} {lappend ::out "bgerror $m"}
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf
        \\    while {[gets $s line] > 0} {if {[regexp {Key: (.*)} $line -> key]} {}}
        \\    puts $s "HTTP/1.1 101 x\nUpgrade: websocket\nConnection: Upgrade\nSec-WebSocket-Accept: [::ztcl::websocket::Accept $key]\n"
        \\    flush $s
        \\}
        \\# The server never answers a close frame.
        \\set srv [socket -server accept -myaddr 127.0.0.1 0]
        \\set url ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/
        \\set n [llength [chan names]]
        \\set c [ztcl::websocket connect $url]
        \\after 50 {ztcl::websocket close $c}
        \\set out [list [catch {ztcl::websocket recv $c -timeout 3000} m o] [dict get $o -errorcode]]
        \\set c [ztcl::websocket connect $url]
        \\after 50 {ztcl::websocket close $c}
        \\lappend out [catch {ztcl::websocket close $c} m] $m [array exists $c]
        \\# The sockets of the client are closed: the ones of the server stay.
        \\lappend out [expr {[llength [chan names]] - $n}]
        \\close $srv
        \\set out
    , "1 {ZTCL WEBSOCKET TOKEN} 0 {} 0 2");
}

test "websocket: a full queue of recv stops the reader and loses no message" {
    try run(patient ++
        \\set srv [ztcl::websocket server 0 {set ::peer} -maxmessage 100000]
        \\set url ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/
        \\proc pair {{n 40}} {
        \\    set ::c [ztcl::websocket connect $::url -maxmessage 100000]
        \\    if {![info exists ::peer]} {vwait ::peer}
        \\    # 40 messages of 50,000 bytes: 20 times the limit.
        \\    for {set i 0} {$i < $n} {incr i} {ztcl::websocket send $::c $i:[string repeat x 50000]}
        \\    full $::peer $n
        \\}
        \\pair
        \\set got {}
        \\for {set i 0} {$i < 40} {incr i} {
        \\    lassign [take $peer] type data
        \\    lappend got [lindex [split $data :] 0] [string length $data]
        \\}
        \\set want {}
        \\for {set i 0} {$i < 40} {incr i} {lappend want $i [expr {50001 + [string length $i]}]}
        \\lappend out [expr {$got eq $want}]
        \\ztcl::websocket send $c last
        \\lappend out [take $peer]
        \\ztcl::websocket close $c
        \\lappend out [take $peer]
        \\ztcl::websocket close $peer
        \\unset peer
        \\# A script of onmessage takes the queue and starts the reader.
        \\pair
        \\set n 0
        \\ztcl::websocket onmessage $peer {apply {{tok type data} {if {$type eq "text" && [incr ::n] == 40} {set ::done 1}}}}
        \\vwait ::done
        \\lappend out $n
        \\ztcl::websocket close $c
        \\ztcl::websocket close $peer
        \\unset peer
        \\# close of a full token gets the close frame of the peer. When it
        \\# gives up, it does not call `Closed`.
        \\pair 8
        \\set ends {}
        \\trace add execution ::ztcl::websocket::Closed enter {apply {{cmd op} {lappend ::ends [lindex $cmd 1]}}}
        \\ztcl::websocket close $peer
        \\lappend out [expr {$peer in $ends}] [take $c]
        \\ztcl::websocket close $c
        \\close $srv
        \\set out
    , "1 {text last} {close {1000 {}}} 40 1 {close {1000 {}}}");
}

test "websocket: a peer cannot send much more than recv takes" {
    try run(patient ++
        \\# Sends 48 messages of 1 MiB as fast as the socket takes them.
        \\proc flood {ch} {
        \\    fconfigure $ch -blocking 0 -buffering none
        \\    set ::sent 0
        \\    fileevent $ch writable [list more $ch [binary format c2Wa* {130 127} 1048576 [string repeat x 1048576]]]
        \\}
        \\proc more {ch frame} {
        \\    if {$::sent == 48} {fileevent $ch writable {}; return}
        \\    puts -nonewline $ch $frame
        \\    incr ::sent
        \\}
        \\rawsrv flood
        \\set c [ztcl::websocket connect ws://127.0.0.1:$port/ -maxmessage 2000000]
        \\# The client holds its limit, the message that went over it, and the
        \\# rest of one read at most. The count of messages that the server
        \\# sent says less: the buffers of the two sockets hold 5 to 13 of them
        \\# on one computer, and up to 36 MB with the limits of its kernel.
        \\full $c 40
        \\set held {}
        \\foreach i {1 2} {
        \\    update
        \\    lappend held [expr {[set ${c}(queued)] + [string length [set ${c}(buf)]]}]
        \\}
        \\lassign $held a b
        \\set out [expr {$a == $b && $a <= 2000000 + 1048640 + 262144}]
        \\set n 0
        \\while {$n < 48} {
        \\    lassign [take $c] type data
        \\    if {$type ne "binary" || [string length $data] != 1048576} break
        \\    incr n
        \\}
        \\lappend out $n $sent
    , "1 48 48");
}
