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
set log0 $log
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
check "a package with no feature" [join [lmap p {http safe opt} {
    string cat "package \"$p\" is not in this build: the build left out the feature $p (rebuild with --keep $p)"
}] \n] [lindex [run::go $tmp/gone] 1]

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

# A program with no file command and no channel has no code for them, and
# `puts` writes through the output of the host (ztcl#1388).
check "hello has no files and no channels" 1 [regexp -line {^strip: dropped [^:]*: (.* )?channels file( |$)} $log0]
put parts.tcl {puts -nonewline "a"; puts stdout b; puts stderr c
puts [string length [encoding convertto utf-8 \u00e9]]
catch {puts nochan x} e; puts $e
foreach c {{open a} {file exists a} {glob *} {source a.tcl} {gets stdin}} {catch $c e; puts "$e: $::errorCode"}}
run::go $ztcl build --strip --allow file,channels --drop-module file,channels -o parts parts.tcl
set f [open "|[list $tmp/parts 2> $tmp/parts.err]" rb]
set out [string trimright [read $f] \n]
close $f
set want "ab\n2\ncan not find channel named \"nochan\""
foreach {c f} {open channels file file glob file source channels gets channels} {
    append want "\ncommand \"$c\" is not in this build: the build left out the feature $f (rebuild with --keep $f): ZTCL STRIPPED $f $c"
}
check "a program with no files and no channels" $want $out
check "puts stderr with no channels" "c\n" [run::readBinary $tmp/parts.err]
# The files of the program itself need no --allow, so their commands stay.
file mkdir lib
put lib/part.tcl {puts "part of [file tail [info script]]"}
put whole.tcl {source [file join [file dirname [info script]] lib part.tcl]}
foreach strip {{} --strip} {
    run::go $ztcl build {*}$strip --embed lib -o whole whole.tcl
    check "a program with a file of its own: $strip" "part of part.tcl" [lindex [run::go $tmp/whole] 1]
}

put source.tcl {source //zipfs:/app/lib/part2.tcl; catch {file exists a} e; puts $e}
put lib/part2.tcl {puts "part 2"}
run::go $ztcl build --strip --embed lib --drop-module file -o source source.tcl
check "source with no command file" "part 2\ncommand \"file\" is not in this build: the build left out the feature file (rebuild with --keep file)" [lindex [run::go $tmp/source] 1]

# A program that reads its own files has no way from there to the host.
put own.tcl "set f \[open \[file join \[file dirname \[info script\]\] lib note.txt\]\]\nputs \[gets \$f\]\nforeach p \$argv {catch {source \$p} e; puts \$e; catch {open \$p} e; puts \$e}\n"
put lib/note.txt own
put host.tcl "puts reached"
foreach strip {{} --strip} {
    run::go $ztcl build {*}$strip --embed lib -o own own.tcl
    set paths [list $tmp/host.tcl host.tcl //zipfs:/../..$tmp/host.tcl]
    set got [split [lindex [run::go $tmp/own {*}$paths] 1] \n]
    check "a program with a file of its own reads it: $strip" own [lindex $got 0]
    # Two lines for each path, and each ends with the reason.
    set why [lmap line [lrange $got 1 end] {string trim [lindex [split $line :] end]}]
    check "and no path from there to the host: $strip" [concat [lrepeat 4 "permission denied"] [lrepeat 2 "no such file or directory"]] $why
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
