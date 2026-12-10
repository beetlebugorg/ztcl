# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The records of a check in the runs, for the panel and the report: the
# cases, the metrics, the pictures, and the story of a failure.

# ---- The records of a check: cases, metrics, shots, signatures ----------

namespace eval panel {
    # Run ID -> its events, for the runs that ended: they do not change.
    variable cache [dict create]
}

# The events of a run, from the cache when the run ended.
proc panel::events {id} {
    variable cache
    if {[dict exists $cache $id]} {return [dict get $cache $id]}
    set events [dev::events::read $id]
    if {[llength $events] && [lindex $events end 1] eq "done"} {dict set cache $id $events}
    return $events
}

# The records of one check in one run: a dict of state, secs, reason,
# sig, step, cases {NAME STATE DETAIL}, metrics NAME -> {VALUE UNIT
# BETTER}, shots {PATH HASH TITLE}, and artifacts {PATH TITLE}.
proc panel::recordsIn {id name} {
    set r [dict create run $id state "" secs "" reason "" sig "" step "" cases {} metrics {} shots {} artifacts {}]
    foreach e [events $id] {
        lassign $e time kind task detail
        if {$task ne $name} continue
        switch -- $kind {
            start {dict set r state run}
            step {dict set r step [lindex $detail 0]}
            case {dict lappend r cases $detail}
            metric {dict set r metrics [lindex $detail 0] [lrange $detail 1 end]}
            shot {dict lappend r shots $detail}
            artifact {dict lappend r artifacts $detail}
            sig {dict set r sig $detail}
            end {
                set reason [lassign $detail state secs]
                dict set r state $state
                dict set r secs $secs
                dict set r reason [join $reason]
            }
        }
    }
    return $r
}

# The records of a check in the run of now, else in its newest run.
proc panel::records {name} {
    variable runId
    variable live
    if {$runId ne "" && [dict exists $live $name] && [dict get $live $name] ne "queued"} {
        return [recordsIn $runId $name]
    }
    foreach id [dev::events::runs] {
        set r [recordsIn $id $name]
        if {[dict get $r state] ne ""} {return $r}
    }
    return [recordsIn "" $name]
}

# The values of each metric of a check over its last runs, oldest first:
# NAME -> {UNIT {VALUE ...}}. The time and the peak memory are metrics too.
# With `until`, the runs after that run do not count.
proc panel::series {name {count 30} {until ""}} {
    set out [dict create]
    set runs [dev::events::runs]
    if {$until ne ""} {set runs [lmap id $runs {if {$id > $until} continue; set id}]}
    set runs [lrange $runs 0 [expr {4 * $count}]]
    set n 0
    foreach id $runs {
        set r [recordsIn $id $name]
        if {[dict get $r state] ni {ok fail}} continue
        dict set r metrics time [list [dict get $r secs] s low]
        dict for {m v} [dict get $r metrics] {
            lassign $v value unit
            if {![string is double -strict $value]} continue
            dict set out $m unit $unit
            dict set out $m values [linsert [expr {[dict exists $out $m values] ? [dict get $out $m values] : {}}] 0 $value]
        }
        if {[incr n] >= $count} break
    }
    return $out
}

# The story of the failures of a check: "new" when the signature of its
# last failure is not in the runs before it, "again N" when the same
# signature failed N times in a row, "flaky" when the check passed and
# failed in the last runs with the same signature, or "".
proc panel::failure {name} {
    set states {}
    foreach id [lrange [dev::events::runs] 0 40] {
        set r [recordsIn $id $name]
        if {[dict get $r state] in {ok fail}} {lappend states [list [dict get $r state] [dict get $r sig]]}
        if {[llength $states] >= 10} break
    }
    if {![llength $states] || [lindex $states 0 0] ne "fail"} {return ""}
    set sig [lindex $states 0 1]
    set again 0
    foreach s $states {
        if {$s ne [list fail $sig]} break
        incr again
    }
    if {$again > 1} {return "again $again"}
    set before [lrange $states 1 end]
    if {[lsearch -exact $before [list fail $sig]] >= 0} {return flaky}
    return new
}
