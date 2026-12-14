# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of ./dev coord (tools/dev/coord.tcl, ztcl#2408): the actions of
# `tick` for each kind of line of the events log, with a queue of two
# workers, where the landed issue ztcl#73 is closed on GitHub (tick reads
# its state with gh, and changes no issue):
#
# - a skip for a Docs run gives nothing; another skip goes to the worker
#   of the issue of the branch, or wakes the coordinator;
# - a land of the now item of a worker moves its queue and tells it the
#   next item;
# - a red main wakes the coordinator;
# - a worker with fewer than two items wakes the coordinator once;
# - a second tick gives nothing, and a line with no end waits.
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/coord.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] coord-test-[pid]]
file delete -force $tmp
file mkdir $tmp/bin $tmp/work
set fails 0

# The null device of the host: Windows has NUL, not /dev/null (ztcl#2436).
set null [expr {$tcl_platform(platform) eq "windows" ? "NUL" : "/dev/null"}]

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}
proc wfile {path text {mode w}} {
    set f [open $path $mode]
    puts -nonewline $f $text
    close $f
}

wfile $tmp/settings.tcl "work [list $tmp/work]\n"
set env(DEV_LANDER) $tmp/settings.tcl

if {[catch {exec gh issue view 73 -R beetlebugorg/ztcl --json state -q .state 2>@1} st] || [string trim $st] ne "CLOSED"} {
    puts "FAIL gh: the test needs gh on the PATH, logged in, to read ztcl#73: $st"
    exit 1
}

proc dev {args} {
    global top null
    set rc [catch {exec sh $top/dev {*}$args 2>$null} out]
    return [list $rc $out]
}
proc tick {} {
    lassign [dev coord tick] rc out
    if {$rc} { return "error: $out" }
    lsearch -all -inline -not [split $out \n] {*QUEUE*}
}

dev queue worker w1
dev queue add w1 ztcl#73 t#2 t#3
dev queue worker w2
dev queue add w2 t#5 t#6

set log $tmp/work/lander-events.log
# The queue commands log QUEUE lines first; tick gives nothing for them.
wfile $log [join {
    "10:00 SKIP t land/5-a (docs run started)"
    "10:01 SKIP t land/5-a (no test)"
    "10:02 SKIP t land/9-b (conflict)"
    "10:03 LANDED ztcl abc123 land/73-c 73"
    "10:04 RED t abc123 3 error: x"
    "10:05 GREEN t abc123 3"
} \n]\n a
set got [tick]
check "skip: to the worker of the issue" [lindex $got 0] [list send w2 "land/5-a of t is skipped: no test. Fix it on the branch, then push it again."]
check "skip: no worker wakes" [lindex $got 1 0] wake
check "land: the next item" [lindex $got 2] [list send w1 "ztcl#73 landed in abc123. Your now item is t#2, then t#3."]
check "red: wake" [lindex $got 3] [list wake "main of t is red: abc123 3 error: x"]
check "the count of actions" [llength $got] 4
lassign [dev queue -json] rc q
check "land: the queue moved" [dict get $q w1 items] {t#2 t#3}

check "a second tick: nothing" [tick] {}

# A worker with one item wakes the coordinator once.
dev queue done w2
set got [tick]
check "short: wake once" $got [list [list wake "w2 has fewer than two items: give it work."]]
check "short: no second wake" [tick] {}

# A worker of the key platform gets no wake for a short queue.
dev queue worker w3
dev queue add w3 t#9
wfile $tmp/settings.tcl "work [list $tmp/work]\nplatform w3\n"
check "short: no wake for a platform worker" [tick] {}

# A line with no end waits for its end.
wfile $log "10:06 RED t def456 1 err" a
check "a line with no end: nothing" [tick] {}
wfile $log "or\n" a
check "the line with its end" [tick] [list [list wake "main of t is red: def456 1 error"]]

# A line that ends with CR LF, as a writer on Windows ends it (#2435).
set f [open $log a]
fconfigure $f -translation binary
puts -nonewline $f "10:07 RED t fed789 2 error\r\n"
close $f
check "a line with CR LF" [tick] [list [list wake "main of t is red: fed789 2 error"]]

lassign [dev coord tools] rc out
check "tools: queue_done" [string match "*queue_done*./dev queue done \$worker*" $out] 1

if {!$fails} { file delete -force $tmp }
puts [expr {$fails ? "coord: $fails failed" : "coord: all passed"}]
exit [expr {$fails > 0}]
