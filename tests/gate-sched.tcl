# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the scheduler of the gate (tools/gate-sched.tcl) and the tables
# of tools/gate.tcl. A simulation runs the scheduler with a clock of its
# own: each check has a time, and the simulation ends the checks in the
# order of their end times. It checks the order with -j 1, the needs,
# the budgets of CPU and memory, the quiet checks, the results after a
# failed or skipped need, and the split of --shard.
#
#   zig-out/bin/ztcl --allow file,channels tests/gate-sched.tcl
#
# The exit status is 1 when a test fails.

set here [file dirname [file normalize [info script]]]
set ::gate_test 1
source [file join $here .. tools gate.tcl]

set ::failed 0
set ::count 0
proc check {name got want} {
    incr ::count
    if {$got ne $want} {
        puts "FAIL $name\n  got:  $got\n  want: $want"
        incr ::failed
    }
}

# Runs the scheduler on a clock of its own. `fails` names the checks
# that fail, and `skips` the checks that are a skip when they start.
# Gives a dict: starts (the checks in the order of their start), status,
# end (the time of the last end), and peak (the largest sums of CPU and
# memory while two or more checks ran). Stops with an error when a need
# has not passed at the start of its check, with -j 2 or more.
proc simulate {order needs info j mem {fails {}} {skips {}}} {
    set status {}
    foreach n $order { dict set status $n pending }
    set prio [sched::priorities $order $needs $info $j]
    set running {}
    set now 0.0
    set starts {}
    set peakCpu 0
    set peakMem 0
    set quietOverlap 0
    while 1 {
        set changed 0
        foreach {n st why} [sched::blocked $order $needs $status $j] {
            dict set status $n $st
            set changed 1
        }
        foreach n [sched::ready $order $needs $info $status $prio $j $mem] {
            if {$n in $skips} {
                dict set status $n skip
                set changed 1
                continue
            }
            if {$j > 1 && [dict exists $needs $n]} {
                foreach d [dict get $needs $n] {
                    if {[dict get $status $d] ne "ok"} { error "$n started before its need $d passed" }
                }
            }
            lappend starts $n
            dict set running $n [expr {$now + [sched::get $info $n time 10]}]
            dict set status $n running
            set changed 1
            if {$j <= 1} break
        }
        if {[dict size $running] > 1} {
            set c 0
            set m 0
            dict for {n e} $running {
                incr c [sched::cpu $info $n $j]
                incr m [sched::get $info $n mem 1]
                if {[sched::get $info $n quiet 0]} { set quietOverlap 1 }
            }
            if {$c > $peakCpu} { set peakCpu $c }
            if {$m > $peakMem} { set peakMem $m }
        }
        if {![dict size $running]} {
            set left 0
            foreach n $order { if {[dict get $status $n] eq "pending"} { incr left } }
            if {!$left} break
            if {!$changed} { error "no check can start: [dict filter $status value pending]" }
            continue
        }
        set next {}
        dict for {n e} $running {
            if {$next eq "" || $e < $next} { set next $e }
        }
        set now $next
        dict for {n e} $running {
            if {$e <= $now} {
                dict unset running $n
                dict set status $n [expr {$n in $fails ? "fail" : "ok"}]
            }
        }
    }
    return [dict create starts $starts status $status end $now peakCpu $peakCpu peakMem $peakMem quietOverlap $quietOverlap]
}

# A small table: a build, checks of the build, a chain of a release
# build, a check of 30 GB, and a quiet check.
set order {build a b c rel rel-check big quiet suite suite-check}
set needs {a build b build c build rel-check rel suite-check suite quiet build}
set info {
    build {cpu 2 mem 4 time 20}
    a {time 5} b {time 5} c {time 50}
    rel {cpu 2 mem 4 time 100} rel-check {time 5}
    big {mem 30 time 10}
    quiet {quiet 1 time 1}
    suite {cpu 4 mem 4 time 80 split 4} suite-check {time 1}
}

# -j 1: the order of the table, one at a time, and a failed need stops
# nothing.
set r [simulate $order $needs $info 1 100 {build}]
check j1-order [dict get $r starts] $order
check j1-failed-need [dict get $r status c] ok
check j1-serial [dict get $r end] [expr {double(20 + 5 + 5 + 50 + 100 + 5 + 10 + 1 + 80 + 1)}]

# -j 4: the needs come first, the budgets hold, and the run is shorter.
set r [simulate $order $needs $info 4 16]
check j4-all-ok [lsort -unique [dict values [dict get $r status]]] ok
check j4-cpu [expr {[dict get $r peakCpu] <= 4}] 1
check j4-mem [expr {[dict get $r peakMem] <= 16}] 1
check j4-shorter [expr {[dict get $r end] < 277}] 1
check j4-quiet-alone [dict get $r quietOverlap] 0
check j4-quiet-last [lindex [dict get $r starts] end] quiet
# The longest chain (rel, then rel-check) starts first.
check j4-priority [lindex [dict get $r starts] 0] rel

# A check over the memory budget runs alone, and the run ends.
set r [simulate $order $needs $info 8 16]
check j8-big-runs [dict get $r status big] ok

# A failed need fails its checks, and their checks, and a skipped need
# makes a skip.
set r [simulate $order $needs $info 4 16 {rel} {suite}]
check fail-need [dict get $r status rel-check] fail
check skip-need [dict get $r status suite-check] skip
check fail-other [dict get $r status a] ok
set chain {x y z}
set r [simulate $chain {y x z y} {x {time 1} y {time 1} z {time 1}} 4 16 {x}]
check fail-chain [list [dict get $r status y] [dict get $r status z]] {fail fail}
check fail-chain-starts [dict get $r starts] x

# blocked gives the reason.
check blocked-reason [sched::blocked {x y} {y x} {x fail y pending} 2] {y fail {needs x, which failed}}
check blocked-j1 [sched::blocked {x y} {y x} {x fail y pending} 1] {}

# A need that is not in the run counts as passed.
check need-outside [sched::ready {a} {a build} {a {time 1}} {a pending} {a 1} 4 16] a

# %N: the CPU weight is at most half of -j, and at least 1.
check cpu-cap [sched::cpu $info suite 2] 1
check cpu-half [sched::cpu $info suite 8] 4
check cpu-floor [sched::cpu {x {cpu 0}} x 4] 1
check split-time [sched::duration $info suite 8] 20.0
check split-time-j4 [sched::duration $info suite 4] 40.0

# validate: a need after its check, and a need that is no check.
check validate-ok [catch {sched::validate $order $needs}] 0
check validate-late [catch {sched::validate {a build} {a build}} m] 1
check validate-late-msg $m "check a needs build, which comes after it"
check validate-none [catch {sched::validate {a} {a nope}} m] 1

# closure: the needs of the needs, in the order of the table.
check closure [sched::closure {p q r s} {s r r q} s] {q r s}

# The shards: each check is in a shard, each shard has the needs of its
# checks, and two runs give the same split.
proc shards {order needs info n} {
    set out {}
    for {set k 0} {$k < $n} {incr k} { lappend out [sched::shard $order $needs $info $k $n] }
    return $out
}
set s3 [shards $order $needs $info 3]
set all {}
foreach s $s3 { lappend all {*}$s }
check shard-cover [lsort -unique $all] [lsort $order]
check shard-same $s3 [shards $order $needs $info 3]
set together 1
foreach s $s3 {
    foreach n $s {
        foreach d [sched::closure $order $needs $n] { if {$d ni $s} { set together 0 } }
    }
}
check shard-needs $together 1
check shard-one [lindex [shards $order $needs $info 1] 0] $order

# The times: a table, the lines of a run with -j 1 and with -j 4.
check times-read [sched::readTimes "# c\nbuild\t24\nunit\t217\nbad\tx\n"] {build 24 unit 217}
check times-run [sched::timesOfRun "ok    build            24 s\n\[01:02\] ok    unit             217 s\nFAIL  x 3 s   y\nskip  site            no\n"] {build 24 unit 217}
check times-format [sched::readTimes [sched::formatTimes {unit build} {build 24 unit 217 other 3}]] {unit 217 build 24 other 3}

# The tables of tools/gate.tcl.
set names {}
foreach {name need command} [gate::checks] { lappend names $name }
check gate-validate [catch {sched::validate $names $gate::needs} m] 0
set bad {}
dict for {n d} $gate::needs {
    if {$n ni $names} { lappend bad $n }
    foreach x $d {
        # A need runs in the same tree as its check: a lane check needs
        # only checks of its lane, and a check of the tree needs only
        # checks of the tree.
        set ln tree
        set lx tree
        if {[dict exists $gate::lanes $n]} { set ln [dict get $gate::lanes $n] }
        if {[dict exists $gate::lanes $x]} { set lx [dict get $gate::lanes $x] }
        if {$ln ne $lx} { lappend bad "$n:$x" }
        if {[dict exists $gate::weights $x quiet]} { lappend bad "quiet $x" }
    }
}
dict for {n l} $gate::lanes { if {$n ni $names} { lappend bad $n } }
dict for {n w} $gate::weights { if {$n ni $names} { lappend bad $n } }
check gate-tables $bad {}
set commands {}
foreach {name need command} [gate::checks] { dict set commands $name $command }
set ginfo [gate::weightsOf $names $commands {}]
set r [simulate $names $gate::needs $ginfo 8 28]
check gate-sim-all [llength [dict get $r starts]] [llength $names]
check gate-sim-cpu [expr {[dict get $r peakCpu] <= 8}] 1
set r [simulate $names $gate::needs $ginfo 1 28]
check gate-sim-j1 [dict get $r starts] $names
set all {}
for {set k 0} {$k < 4} {incr k} { lappend all {*}[sched::shard $names $gate::needs $ginfo $k 4] }
check gate-shard-cover [lsort -unique $all] [lsort $names]

if {$failed} {
    puts "gate-sched: $failed of $count tests failed"
    exit 1
}
puts "gate-sched: $count tests passed"
