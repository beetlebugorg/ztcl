# SPDX-License-Identifier: BSD-2-Clause
#
# The scheduler of tools/gate.tcl: pure procs with no I/O, so that
# tests/gate-sched.tcl can test them with a clock of its own.
#
# A check has a name, a list of needs (the checks that must pass
# first), a CPU weight, a memory weight in GB, a time in seconds from
# tools/gate-times.tsv, and a flag `quiet`.
#
# - With -j 1, the checks run one at a time in the order of the table,
#   as before the scheduler. A failed need stops nothing.
# - With -j N, a check is ready when each of its needs passed. A need
#   that is not in the run counts as passed. The ready checks start in
#   the order of their priority while the sum of the CPU weights stays
#   at N or less and the sum of the memory weights stays at the memory
#   budget or less. When no check runs, the first ready check starts
#   even if it is over the budget. The CPU weight of one check is at
#   most half of N, so a check with many parts leaves room for others.
# - The priority of a check is the length of the longest path from its
#   start to the end of the run: its time plus the largest priority of
#   the checks that need it. The longest chains thus start first.
# - A quiet check (a check that measures time) starts only when no other
#   check runs and each other check is done.
# - A check whose need failed fails, and a check whose need was skipped
#   is a skip, with the name of the need as the reason.
#
# --shard K/N splits the checks over N runs: the checks go in the order
# of the time of the check and its needs, longest first, each to the
# shard where it adds the least time. A check takes its needs with it:
# a need that is in another shard runs in this shard too.

namespace eval sched {}

# The weights of a check in `info`, a dict of dicts with the keys cpu,
# mem, time, quiet, and split.
proc sched::get {info name key {default 0}} {
    if {[dict exists $info $name $key]} { return [dict get $info $name $key] }
    return $default
}

# The CPU weight of a check in a run of -j `j`: its weight, at most half
# of j, so that one check leaves room for others.
proc sched::cpu {info name j} {
    set c [get $info $name cpu 1]
    set top [expr {max(1, $j / 2)}]
    if {$c > $top} { set c $top }
    if {$c < 1} { set c 1 }
    return $c
}

# Gives an error when a need is not a check or comes after its check in
# `order`. The order of the table is then an order that runs each need
# first.
proc sched::validate {order needs} {
    set seen {}
    foreach n $order {
        if {[dict exists $needs $n]} {
            foreach d [dict get $needs $n] {
                if {$d ni $order} { error "check $n needs $d, which is not a check" }
                if {![dict exists $seen $d]} { error "check $n needs $d, which comes after it" }
            }
        }
        dict set seen $n 1
    }
}

# The needs of `name` in `needs`, and their needs, in the order of
# `order`, with `name` last.
proc sched::closure {order needs name} {
    set want [dict create $name 1]
    set todo [list $name]
    while {[llength $todo]} {
        set todo [lassign $todo n]
        if {![dict exists $needs $n]} continue
        foreach d [dict get $needs $n] {
            if {![dict exists $want $d]} {
                dict set want $d 1
                lappend todo $d
            }
        }
    }
    set out {}
    foreach n $order { if {[dict exists $want $n]} { lappend out $n } }
    return $out
}

# The time of one check: its time from the table divided by the count of
# its parts that run at one time (its CPU weight, for a check with a
# split).
proc sched::duration {info name j} {
    set t [get $info $name time 10]
    set s [get $info $name split 1]
    if {$s > 1} { set s [cpu $info $name $j] }
    return [expr {double($t) / $s}]
}

# The priority of each check: a dict from the name to seconds.
proc sched::priorities {order needs info j} {
    set users {}
    foreach n $order {
        if {[dict exists $needs $n]} {
            foreach d [dict get $needs $n] { dict lappend users $d $n }
        }
    }
    set prio {}
    foreach n [lreverse $order] {
        set best 0.0
        if {[dict exists $users $n]} {
            foreach u [dict get $users $n] {
                if {[dict exists $prio $u] && [dict get $prio $u] > $best} { set best [dict get $prio $u] }
            }
        }
        dict set prio $n [expr {[duration $info $n $j] + $best}]
    }
    return $prio
}

# The pending checks that cannot run because a need failed or was
# skipped: a list of name, state (fail or skip), and reason. With -j 1
# the list is empty: each check runs, as before the scheduler.
proc sched::blocked {order needs status j} {
    if {$j <= 1} { return {} }
    set out {}
    foreach n $order {
        if {[dict get $status $n] ne "pending" || ![dict exists $needs $n]} continue
        foreach d [dict get $needs $n] {
            if {![dict exists $status $d]} continue
            set s [dict get $status $d]
            if {$s eq "fail"} {
                lappend out $n fail "needs $d, which failed"
                dict set status $n fail
                break
            }
            if {$s eq "skip"} {
                lappend out $n skip "needs $d, which was skipped"
                dict set status $n skip
                break
            }
        }
    }
    return $out
}

# The checks to start now. `status` maps each check of the run to
# pending, running, ok, fail, or skip. `prio` comes from priorities,
# `j` is the CPU budget, and `mem` the memory budget in GB.
proc sched::ready {order needs info status prio j mem} {
    set usedCpu 0
    set usedMem 0
    set running 0
    set otherLeft 0
    foreach n $order {
        set s [dict get $status $n]
        if {$s eq "running"} {
            incr running
            incr usedCpu [cpu $info $n $j]
            set usedMem [expr {$usedMem + [get $info $n mem 1]}]
        }
        if {($s eq "pending" || $s eq "running") && ![get $info $n quiet 0]} { incr otherLeft }
    }
    if {$j <= 1} {
        if {$running} { return {} }
        foreach n $order {
            if {[dict get $status $n] eq "pending"} { return [list $n] }
        }
        return {}
    }
    # The ready checks, by priority and then by the order of the table.
    set cand {}
    set i 0
    foreach n $order {
        incr i
        if {[dict get $status $n] ne "pending"} continue
        set ok 1
        if {[dict exists $needs $n]} {
            foreach d [dict get $needs $n] {
                if {[dict exists $status $d] && [dict get $status $d] ne "ok"} { set ok 0; break }
            }
        }
        if {$ok} { lappend cand [list $n [dict get $prio $n] $i] }
    }
    set cand [lsort -integer -index 2 $cand]
    set cand [lsort -real -decreasing -index 1 $cand]
    set start {}
    foreach item $cand {
        set n [lindex $item 0]
        if {[get $info $n quiet 0]} {
            if {$running == 0 && $otherLeft == 0 && ![llength $start]} { return [list $n] }
            continue
        }
        set c [cpu $info $n $j]
        set m [get $info $n mem 1]
        if {($running == 0 && ![llength $start]) || ($usedCpu + $c <= $j && $usedMem + $m <= $mem)} {
            lappend start $n
            incr usedCpu $c
            set usedMem [expr {$usedMem + $m}]
        }
    }
    return $start
}

# The checks of shard k (from 0) of n, in the order of `order`.
proc sched::shard {order needs info k n} {
    set items {}
    set i 0
    foreach c $order {
        set cost 0.0
        set cl [closure $order $needs $c]
        foreach x $cl { set cost [expr {$cost + [get $info $x time 10]}] }
        lappend items [list $c $cost [incr i] $cl]
    }
    set items [lsort -integer -index 2 $items]
    set items [lsort -real -decreasing -index 1 $items]
    set loads [lrepeat $n 0.0]
    set sets [lrepeat $n {}]
    foreach it $items {
        lassign $it c cost idx cl
        set placed 0
        foreach s $sets { if {[dict exists $s $c]} { set placed 1; break } }
        if {$placed} continue
        set best -1
        set bestLoad 0.0
        for {set s 0} {$s < $n} {incr s} {
            set add 0.0
            foreach x $cl {
                if {![dict exists [lindex $sets $s] $x]} { set add [expr {$add + [get $info $x time 10]}] }
            }
            set l [expr {[lindex $loads $s] + $add}]
            if {$best < 0 || $l < $bestLoad} { set best $s; set bestLoad $l }
        }
        set d [lindex $sets $best]
        foreach x $cl { dict set d $x 1 }
        lset sets $best $d
        lset loads $best $bestLoad
    }
    set out {}
    set d [lindex $sets $k]
    foreach c $order { if {[dict exists $d $c]} { lappend out $c } }
    return $out
}

# Reads a table of times: one line `name<TAB>seconds` for each check.
# A line that starts with # is a comment.
proc sched::readTimes {text} {
    set out {}
    foreach line [split $text \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        lassign [split $line \t] name secs
        if {[string is integer -strict $secs]} { dict set out $name $secs }
    }
    return $out
}

# The times of the `ok NAME N s` lines of the output of a run, as a
# dict. A line with a time stamp in front (the lines of a run with -j)
# counts too.
proc sched::timesOfRun {text} {
    set out {}
    foreach line [split $text \n] {
        if {[regexp {^(?:\[[0-9:]+\] +)?ok +(\S+) +([0-9]+) s$} $line -> name secs]} {
            dict set out $name $secs
        }
    }
    return $out
}

# The text of a table of times, in the order of `order`, then each other
# name in the order of the dict.
proc sched::formatTimes {order times} {
    set text "# The time in seconds of each check of tools/gate.tcl, from one run\n# with -j 1. `tools/gate.tcl --times-from RUN.out` writes it again.\n"
    set done {}
    foreach n $order {
        if {[dict exists $times $n]} {
            append text "$n\t[dict get $times $n]\n"
            dict set done $n 1
        }
    }
    dict for {n t} $times {
        if {![dict exists $done $n]} { append text "$n\t$t\n" }
    }
    return $text
}
