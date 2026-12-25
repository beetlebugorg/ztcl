# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks `ztcl build --strip` (docs/strip.md): a program with no
# capability gets a runtime with no regexp and no clock, smaller than the
# full runtime; a dropped command gives the error that names it; --check
# and --profile run their tests.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/strip.tcl [ztcl]
#
# The default program is zig-out/bin/ztcl. It needs zig on the PATH.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set top [file dirname [file dirname [file normalize [info script]]]]
set ztcl [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $top zig-out bin ztcl]}]]
set tmp [run::tmpdir ztcl-strip]
set ::env(ZTCL_SRC) $top
set ::env(ZTCL_STRIP_CACHE) $tmp/cache
cd $tmp
set fail 0

proc put {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}
proc check {name want got} {
    if {$want eq $got} {
        puts "ok: $name"
    } else {
        puts "FAIL: $name\n  want: $want\n  got:  $got"
        set ::fail 1
    }
}

put hello.tcl "puts \"hello, \$argv\"\n"
lassign [run::go $ztcl build --strip --check -o hello hello.tcl] rc log
check "hello runs" "hello, a b" [lindex [run::go $tmp/hello a b] 1]
if {![string match "*dropped (not used): regexp oo coroutine binary*" $log]} {
    puts "FAIL: the report of hello"
    puts $log
    set fail 1
}
if {![string match "*check: the tests passed*" $log]} {
    puts "FAIL: --check of hello"
    set fail 1
}

# Hello world has no code of a module: each one is in the line of the dropped
# modules, and none in a line of the kept features (ztcl#2620).
set gone [regexp -line -inline {^strip: dropped \(no package require\): (.*)$} $log]
foreach m {tls typeset speech wasmrt tensor c64 avr markdown template html crypto} {
    if {$m ni [lindex $gone 1]} {
        puts "FAIL: hello has the module $m"
        set fail 1
    }
}

# A package keeps what its own script needs: http reads with fileevent.
put web.tcl {package require http
proc serve {s args} {
    fconfigure $s -translation crlf -blocking 0
    fileevent $s readable [list answer $s]
}
proc answer s {
    while {[gets $s line] > 0} {}
    if {[fblocked $s]} return
    puts -nonewline $s "HTTP/1.0 200 OK\nContent-Length: 2\n\nhi"
    close $s
}
set srv [socket -server serve -myaddr 127.0.0.1 0]
set t [http::geturl http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/ -timeout 20000]
puts "[http::ncode $t] [http::data $t]"}
run::go $ztcl build --strip --allow package,channels,socket,event,clock -o web web.tcl
check "a program with http" "200 hi" [lindex [run::go $tmp/web] 1]

# A package of ztcl is in a program only with its features (ztcl#1390): not
# without a `package require` of it, and `http` and `safe` not without the
# commands that they run on. `cookiejar` needs `http`, and `safe` needs `opt`,
# so all four go.
foreach {bin has} {hello 0 web 1} {
    set f [open $tmp/$bin rb]
    set bytes [read $f]
    close $f
    foreach {name text} {http "namespace eval ::http" safe "namespace eval ::safe" browser "namespace eval ::ztcl::browser"} {
        check "$bin and the text of $name" [expr {$has && $name eq "http"}] [expr {[string first $text $bytes] >= 0}]
    }
}
put gone.tcl {foreach p {http safe opt} {catch {package require $p} e; puts $e}}
run::go $ztcl build --strip --allow package --drop-module http,cookiejar,safe,opt -o gone gone.tcl
check "a package with no feature" "can't find package http\ncan't find package safe\ncan't find package opt" [lindex [run::go $tmp/gone] 1]

# A package keeps the packages that it requires: browser needs cdp, and cdp
# needs websocket.
put chain.tcl {puts [package require ztcl::browser]
puts [llength [info commands ::ztcl::websocket::connect]]}
run::go $ztcl build --strip --allow package,socket,event,channels,file,exec,env,clock -o chain chain.tcl
check "a package that requires others" "1.0\n1" [lindex [run::go $tmp/chain] 1]

# Parts that no word of the scripts shows (ztcl#2620): the zones go with
# `clock`, the objects with `oo`, and the tables of the encodings with the
# word `encoding`. A program does not read the locale.
put enc.tcl {puts [encoding convertfrom shiftjis \x82\xa0]
puts [catch {info object class x} e]}
run::go $ztcl build --strip -o enc enc.tcl
check "the encodings stay for the command" "\u3042\n1" [lindex [run::go $tmp/enc] 1]
run::go $ztcl build --strip --keep encodings -o large hello.tcl
check "hello has no encodings" 1 [expr {[file size $tmp/large] - [file size $tmp/hello] > 400000}]
put loc.tcl {puts [encoding system]; puts \u0436}
run::go $ztcl build --strip --allow env --drop-module encodings -o loc loc.tcl
check "a program writes UTF-8 in each locale" "utf-8\n\u0436" [lindex [run::go /usr/bin/env LC_ALL=ru_RU.KOI8-R $tmp/loc] 1]
set f [open $tmp/hello rb]
set bytes [read $f]
close $f
check "hello has no zones" 0 [expr {[string first "US/Eastern" $bytes] >= 0}]

# The runtime has no code for a stack trace of a panic (ztcl#1389).
set f [open $tmp/hello rb]
set bytes [read $f]
close $f
check "no stack trace of a panic" {1 0} [list [expr {[string first "panic: " $bytes] >= 0}] [expr {[string first "Cannot print stack trace" $bytes] >= 0}]]

put dropped.tcl "catch {regexp a a} e\nputs \$e\nputs \$::errorCode\ncatch {clock seconds} e\nputs \$e\n"
run::go $ztcl build --strip --drop-module regexp -o dropped dropped.tcl
check "a dropped command" {command "regexp" is not in this build: the build left out the feature regexp (rebuild with --keep regexp)
ZTCL STRIPPED regexp regexp
command "clock" is not in this build: the build left out the feature clock (rebuild with --keep clock)} [lindex [run::go $tmp/dropped] 1]
if {[lindex [run::go $ztcl build --strip --drop-module regexp --check -o dropped dropped.tcl] 0] == 0} {
    puts "FAIL: --check passed with a dropped command"
    set fail 1
} else {
    puts "ok: --check finds a dropped command"
}

# The files of the host in a program: with channels as with file, and never
# without them or outside --root.
file mkdir jail
put note.txt outside
put jail/note.txt inside
put read.tcl "if {\[catch {open \[lindex \$argv 0\]} f\]} {puts no} else {puts \[gets \$f\]}\n"
foreach {name flags want} [list channels {--allow channels} outside none {} no root [list --allow channels --root $tmp/jail] inside] {
    run::go $ztcl build {*}$flags -o read-$name read.tcl
    check "a file of the host: $name" $want [lindex [run::go $tmp/read-$name note.txt] 1]
    if {$name eq "root"} {check "a path above the root" no [lindex [run::go $tmp/read-root ../note.txt] 1]}
    file delete read-$name
}

put dyn.tcl "set c \[string cat reg exp\]\nputs \[\$c a+ caab\]\n"
lassign [run::go $ztcl build --strip --profile -o dyn dyn.tcl] rc log
if {![string match "*kept (ran in the profile): regexp*" $log]} {
    puts "FAIL: --profile"
    puts $log
    set fail 1
}
check "a profile run" 1 [lindex [run::go $tmp/dyn] 1]
cd $top
file delete -force $tmp
run::cleanup
exit $fail
