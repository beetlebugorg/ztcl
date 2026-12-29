# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the run of the checks in lanes (tools/dev/check/lanes.tcl):
# the units of -uses, their order, the program zig that lets at most N
# runs of zig go at the same time, and the clock of the limit of a check
# that stops while the check waits for a build (tools/dev/check/run.tcl).
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/check-lanes.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

set root [file join $top .zig-cache check-lanes-[pid]]
file delete -force $root
file mkdir $root
namespace eval dev {
    proc fail {text} {error $text}
    proc path {args} {file join $::root {*}$args}
    proc read {p} {set f [open $p r]; try {::read $f} finally {close $f}}
    proc write {p text {mode w}} {set f [open $p $mode]; puts -nonewline $f $text; close $f}
    proc git {args} {
        if {$args eq "rev-parse --git-common-dir"} {return $::root}
        error "git $args"
    }
}
namespace eval dev::events {proc emit {args} {}}
namespace eval dev::check {}
source [file join $top tools dev check run.tcl]
source [file join $top tools dev check lanes.tcl]

# ---- The units of -uses, and their order ------------------------------

# A table: a <- b (b uses a), c, d <- e, and f that uses both b and e.
set dev::check::checks [dict create]
foreach {n uses} {a {} b a c {} d {} e d f {b e} g {}} {
    dict set dev::check::checks $n [dict create uses $uses]
}
check units [dev::check::units {a b c d e f g}] {{a b d e f} c g}
check units-alone [dev::check::units {c g}] {c g}
# A check whose used check is not in the run is a unit of its own.
check units-missing [dev::check::units {b c}] {b c}

# The quick units first, in the order of the table, then the longest
# first; a check with no time counts 60 s.
set times [dict create a 2 b 3 c 400 d 1 e 200 g 4]
check order [dev::check::orderUnits {{a b} c {d e} g {f}} $times] {{a b} g c {d e} f}
check order-unknown [dev::check::orderUnits {{f} {c}} $times] {c f}

# The times of the checks: a run adds its times to the file.
dev::check::writeTimes [dict create a 2 b 3]
dev::check::writeTimes [dict create b 5 c 9]
check times [dev::check::readTimes] [dict create a 2 b 5 c 9]

# ---- The clock of the limit stops while a check waits ------------------

set waits [file join $root waits]
file mkdir $waits
set log [file join $root w.log]
dev::write $log ""
set now [clock milliseconds]
set h [dict create name w log $log status $log.status top [pid] limit 1 \
    end [expr {$now + 60000}] last [expr {$now - 2000}] waits $waits done 0 \
    r [dict create state "" reason "" failed {} peak 0 offset 0 part ""]]
set h2 [dev::check::poll $h]
check clock-runs [expr {[dict get $h2 end] == $now + 60000}] 1
dev::write [file join $waits [pid]] ""
set h2 [dev::check::poll $h]
check clock-stops [expr {[dict get $h2 end] >= $now + 62000}] 1
check clock-not-done [dict get $h2 done] 0
# The mark of a zig that KILL ended: the clock runs, and the mark goes.
if {$tcl_platform(platform) ne "windows"} {
    file delete [file join $waits [pid]]
    dev::write [file join $waits 999997] ""
    set h2 [dev::check::poll $h]
    check clock-dead-mark [expr {[dict get $h2 end] == $now + 60000}] 1
    check clock-dead-mark-gone [glob -nocomplain -directory $waits *] {}
}

# ---- The lanes: a folder that no run made stays -------------------------

set wt [file join $root tree-lane2]
file mkdir $wt
dev::write [file join $wt mine.txt] "the work of a person"
check lane-foreign [catch {dev::check::dropLane $wt} msg] 1
check lane-foreign-says [string match "*is in the place of a lane*" $msg] 1
check lane-foreign-stays [file exists [file join $wt mine.txt]] 1
# A lane with its mark goes.
file mkdir [file join $root gd]
dev::write [file join $wt .git] "gitdir: ../gd\n"
dev::write [file join $root gd dev-lane] "1\n"
check lane-is [dev::check::isLane $wt] 1
dev::check::dropLane $wt
check lane-gone [file exists $wt] 0
# No folder: dropLane only prunes.
check lane-none [catch {dev::check::dropLane $wt}] 0

# ---- The program zig with its slots -------------------------------------

if {$tcl_platform(platform) eq "windows"} {
    puts "skip zig slots: the program is for sh on a Unix host"
} else {
    # A zig that writes a line when it starts and one when it ends, and
    # sleeps a little. The lines of the log are in the order of time.
    set fake [file join $root real-zig]
    dev::write $fake "#!/bin/sh\necho start >> '$root/zig.log'\nsleep 0.4\necho end >> '$root/zig.log'\n\[ \"\$1\" = fail \] && exit 7\nexit 0\n"
    file attributes $fake -permissions 0755
    set zenv [dev::check::zigSlots [file join $root zig] 2]
    set zenv [dict replace $zenv DEV_ZIG_REAL $fake DEV_ZIG_WAIT [file join $root zig wait w]]
    set words [join [lmap {k v} $zenv {dev::check::shellWord $k=$v}]]
    exec sh -c "for i in 1 2 3 4 5; do env $words zig build & done; wait"
    # The most runs at the same time, from the log.
    set lines [split [string trim [dev::read $root/zig.log]] \n]
    set n 0
    set most 0
    foreach line $lines {
        incr n [expr {$line eq "start" ? 1 : -1}]
        if {$n > $most} {set most $n}
    }
    check slots-runs [llength $lines] 10
    check slots-most $most 2
    check slots-free [glob -nocomplain -directory [file join $root zig slots] *] {}
    check slots-no-wait [glob -nocomplain -directory [file join $root zig wait w] *] {}
    # The exit status of zig is the one of the program.
    check slots-status [catch {exec sh -c "env $words zig fail"}] 1
    check slots-status-code [lindex $::errorCode 2] 7
    # A slot whose process is gone is free again.
    file mkdir [file join $root zig slots 1] [file join $root zig slots 2]
    dev::write [file join $root zig slots 1 pid] 999999\n
    dev::write [file join $root zig slots 2 pid] 999998\n
    check slots-stale [catch {exec sh -c "env $words zig build"}] 0
    # A zig that zig starts needs no slot: with each slot held by a live
    # process, it still runs.
    file delete -force [file join $root zig slots]
    file mkdir [file join $root zig slots 1] [file join $root zig slots 2]
    dev::write [file join $root zig slots 1 pid] [pid]\n
    dev::write [file join $root zig slots 2 pid] [pid]\n
    check slots-held [catch {exec sh -c "env $words DEV_ZIG_HELD=1 zig build"}] 0
    # A wait has a limit: with each slot held, zig fails after it.
    set t0 [clock seconds]
    check slots-wait-max [catch {exec sh -c "env $words DEV_ZIG_WAIT_MAX=2 zig build"} msg] 1
    check slots-wait-max-says [string match "*no free slot*" $msg] 1
    check slots-wait-max-time [expr {[clock seconds] - $t0 < 10}] 1
    check slots-wait-max-no-mark [glob -nocomplain -directory [file join $root zig wait w] *] {}
    # A zig stopped while it waits leaves no mark.
    set code [exec sh -c "env $words zig build & p=\$!; sleep 1.5; kill -TERM \$p; wait \$p; echo \$?" 2>/dev/null]
    check slots-term $code 143
    check slots-term-no-mark [glob -nocomplain -directory [file join $root zig wait w] *] {}
    # A slot with no pid is free again after DEV_ZIG_BARE seconds.
    file delete -force [file join $root zig slots]
    file mkdir [file join $root zig slots 1] [file join $root zig slots 2]
    check slots-bare [catch {exec sh -c "env $words DEV_ZIG_BARE=2 DEV_ZIG_WAIT_MAX=8 zig build"}] 0
    # It frees the first bare slot, runs in it, and gives it back.
    check slots-bare-free [file exists [file join $root zig slots 1]] 0
}

file delete -force $root
if {$fails} {
    puts "check-lanes: $fails failed"
    exit 1
}
puts "check-lanes: each test passed"
