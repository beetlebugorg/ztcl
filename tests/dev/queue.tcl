# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of ./dev queue (tools/dev/queue.tcl, ztcl#2408): the queue of a
# worker after add, first, done, drop, and note; short, with its exit
# code; and sync with a fake gh, where the issue t#1 is closed.
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/queue.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] queue-test-[pid]]
file delete -force $tmp
file mkdir $tmp/bin
set fails 0

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}
proc wfile {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

wfile $tmp/settings.tcl "work [list $tmp/work]\n"
set env(DEV_LANDER) $tmp/settings.tcl
# The fake gh: the issue 1 is closed, each other issue is open.
wfile $tmp/bin/gh "#!/bin/sh\nif \[ \"\$3\" = 1 \]; then echo CLOSED; else echo OPEN; fi\n"
# The tool runs it through DEV_GH: Windows runs no script in sh by its
# name, and has no mode bits.
set env(DEV_GH) [list sh $tmp/bin/gh]

proc dev {args} {
    global top
    set rc [catch {exec sh $top/dev {*}$args 2>@1} out]
    return [list $rc $out]
}
# The items of a worker, from the file.
proc items {w} {
    lassign [dev queue -json] rc q
    dict get $q $w items
}

dev queue worker w1 -session s1
dev queue add w1 t#2 t#3
check "add" [items w1] {t#2 t#3}
dev queue first w1 t#1
check "first" [items w1] {t#1 t#2 t#3}
dev queue first w1 t#3
check "first: an item of the queue moves" [items w1] {t#3 t#1 t#2}
dev queue first w1 t#1 t#2
check "first: two items move" [items w1] {t#1 t#2 t#3}
dev queue note w1 builds it
lassign [dev queue] rc out
check "the line of a worker" [regexp {^w1 +now t#1 +next t#2 +\+1  \| builds it$} $out] 1
dev queue drop w1 t#3
check "drop" [items w1] {t#1 t#2}

lassign [dev queue short] rc out
check "short: two items is enough" $rc 0
dev queue done w1
check "done" [items w1] {t#2}
lassign [dev queue short] rc out
check "short: one item needs work" $rc 1

dev queue first w1 t#1
lassign [dev queue sync -dry] rc out
check "sync -dry: the change" [string match "*dry: w1 done t#1 (closed)*" $out] 1
check "sync -dry: no change" [items w1] {t#1 t#2}
dev queue sync
check "sync: the closed issue is done" [items w1] {t#2}

lassign [dev queue drop w1 t#9] rc out
check "drop of an unknown item" $rc 1
lassign [dev queue add nobody t#1] rc out
check "add for an unknown worker" $rc 1

dev queue worker w1 -remove
check "remove" [lindex [dev queue -json] 1] ""
set f [open $tmp/work/lander-events.log]
set log [read $f]
close $f
check "the events log" [regexp -line {^\d\d:\d\d QUEUE w1 done t#1 \(closed\)$} $log] 1

if {!$fails} { file delete -force $tmp }
puts [expr {$fails ? "queue: $fails failed" : "queue: all passed"}]
exit [expr {$fails > 0}]
