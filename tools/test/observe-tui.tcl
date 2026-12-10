# Runs the panel of `ztcl top` on a pseudo-terminal against a real
# program with --observe, sends keys, and checks the screen that a
# terminal shows, through ztcl::vt.
#
#   ztcl --allow file,channels,exec,event,clock [--exec-env NAME=VALUE ...] --tclsh tools/test/observe-tui.tcl RUNNER
#
# RUNNER is the ztcl program to test. The script starts RUNNER --observe
# on a small program with a busy thread, waits for its address, starts
# `RUNNER top ADDRESS` on an 80x24 PTY, and checks the threads, the
# memory view, the help, and the end with q. It prints one line for each
# check, and the screen of a failed one, and exits with 1 when one fails.
# The children get only the environment of --exec-env: on Windows the
# program and the panel need the same LOCALAPPDATA, the folder of the
# token file.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::vt
set runner [lindex $argv 0]
set fails 0
proc check {name ok} {
    puts "[expr {$ok ? {ok  } : {FAIL}}] $name"
    if {!$ok} {
        incr ::fails
        # The screen of the failure, with ASCII marks for the console.
        if {[info exists ::vt]} { puts [string map {● * ○ o █ # └ L › > … ~ ↑ ^ ↓ v ▏ |} [screen]] }
    }
}

# The program: a thread in a loop of a proc, and a main loop of timers.
set app [file join [pwd] .zig-cache observe-tui-app.tcl]
set f [open $app w]
puts $f {
    set t [thread::create {
        proc poll {} { while 1 { incr n } }
        thread::wait
    }]
    thread::send -async $t poll
    proc tick {} { after 50 tick }
    tick
    after 10000 { set ::done 1 }
    vwait ::done
}
close $f
set prog [open |[list $runner --allow thread,event --observe $app 2>@1] r]
fconfigure $prog -blocking 0
set addr ""
set until [expr {[clock milliseconds] + 10000}]
while {$addr eq "" && [clock milliseconds] < $until} {
    if {[gets $prog line] > 0 && [regexp {observe at (.*)$} $line -> addr]} break
    after 20
}
check "the program serves at an address" [expr {$addr ne ""}]

set vt [ztcl::vt new -size {80 24}]
set t [ztcl::pty spawn -size {80 24} -- $runner top $addr]
# ztcl::vt feed takes text and feeds its UTF-8 form, so the channel
# decodes UTF-8; -translation lf keeps each CR.
fconfigure $t -blocking 0 -encoding utf-8 -translation lf
proc pump {ms} {
    set until [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $until} {
        set b [read $::t]
        if {$b ne ""} { ztcl::vt feed $::vt $b }
        after 20
    }
}
proc screen {} { join [ztcl::vt rows $::vt] \n }
proc key {k} { puts -nonewline $::t $k; flush $::t }

pump 1500
set s [screen]
check "the top line has the state, the program, and the pid" [regexp {● observe-tui-app\.tcl +pid \d+ +up \d+:\d\d} $s]
check "a row for main" [regexp {\n.{1,4}main +[●○] (busy|idle)} $s]
check "a busy thread in poll" [regexp {tid0x\w+ +● busy .* poll} $s]
check "the keys line" [regexp {THREADS +↑↓ +move +enter +detail +\? +help +q +quit} $s]

key 2
pump 600
check "2 shows the memory" [regexp {NAME +USED +PEAK +LIMIT +USE} [screen]]
key ?
pump 600
check "? shows the keys" [string match "*Keys*move the cursor*" [screen]]
key x
key 1
pump 400
key q
pump 800
check "q ends the panel" [expr {[ztcl::pty status $t] ne "running"}]

close $t
# The program ends by itself after 10 s, and removes its socket and its
# token file. The token of a Unix socket is next to it.
set until [expr {[clock milliseconds] + 15000}]
while {![eof $prog] && [clock milliseconds] < $until} { read $prog; after 50 }
check "the program ends" [eof $prog]
catch {close $prog}
if {[string index $addr 0] eq "/"} {
    check "the socket and the token file are gone" [expr {![file exists $addr] && ![file exists $addr.token]}]
}
file delete $app
exit [expr {$fails > 0}]
