# SPDX-License-Identifier: BSD-2-Clause
#
# The model of the dev panel (main.tcl): the checks with their last
# results, the past runs, and the run that goes on now. It reads the
# table of the checks through the dev tool, and the records of the runs
# in .dev/runs/ (tools/dev/lib/events.tcl). It draws nothing.
#
#   panel::checks            the checks: name -> {area needs uses command}
#   panel::history           name -> the results of the last runs, newest first
#   panel::runs              the past runs, newest first: {id when what ok fail skip secs}
#   panel::start ARGS        starts ./dev check run ARGS as a child
#   panel::poll              reads the new events of the run of now
#   panel::stop              stops the run of now
#
# A result is a dict: run, state (ok, fail, skip, or run), secs, reason.

namespace eval panel {
    # The run of now: its process (none for a run of a terminal), its ID,
    # and the count of events read.
    variable child ""
    variable outside 0
    variable runId ""
    variable seen 0
    # name -> the state of the run of now: queued, run, ok, fail, skip.
    variable live [dict create]
    # name -> the time of the start of its run of now, in ms.
    variable started [dict create]
}

proc panel::checks {} {
    return $::dev::check::checks
}

proc panel::areas {} {
    dict keys $::dev::check::areas
}

# The results of each check in the past runs, newest first, at most 12.
proc panel::history {} {
    set out [dict create]
    foreach id [dev::events::runs] {
        foreach e [dev::events::read $id] {
            lassign $e time kind task detail
            if {$kind ne "end"} continue
            set reason [lassign $detail state secs]
            if {[dict exists $out $task] && [llength [dict get $out $task]] >= 12} continue
            dict lappend out $task [dict create run $id state $state secs $secs reason [join $reason]]
        }
    }
    return $out
}

# The past runs, newest first: each one a dict of id, when, what, ok,
# fail, skip, secs, and done (0 while it runs).
proc panel::runs {} {
    lmap id [dev::events::runs] {
        set r [dict create id $id when "" what "" ok 0 fail 0 skip 0 secs 0 done 0]
        set first ""
        set last ""
        foreach e [dev::events::read $id] {
            lassign $e time kind task detail
            if {$first eq ""} {set first $time}
            set last $time
            switch -- $kind {
                run {dict set r what "$task $detail"}
                end {dict incr r [lindex $detail 0]}
                done {dict set r done 1}
            }
        }
        if {$first eq ""} continue
        dict set r when [clock format [expr {$first / 1000}] -format "%b %d %H:%M"]
        dict set r start $first
        dict set r secs [expr {($last - $first) / 1000}]
        set r
    }
}

# Starts `./dev check run ARGS -ui none` as a child.
proc panel::start {args} {
    variable child
    variable runId
    variable seen
    variable live
    variable started
    if {$child ne ""} {return 0}
    set before [latest]
    set child [exec [dev::path dev] check run {*}$args -ui none > /dev/null 2>@1 &]
    # The run writes its ID to .dev/runs/latest when it starts.
    for {set i 0} {$i < 100 && [latest] eq $before} {incr i} {after 50}
    set runId [latest]
    set seen 0
    set live [dict create]
    set started [dict create]
    return 1
}

# The ID of the newest run, or "".
proc panel::latest {} {
    if {[catch {string trim [dev::read [dev::path .dev runs latest]]} id]} {return ""}
    return $id
}

# Reads the new events of the run of now. Gives the list of the new
# events, and ends the run when its last event came.
proc panel::poll {} {
    variable child
    variable runId
    variable seen
    variable live
    variable started
    if {$runId eq ""} {return {}}
    set events [dev::events::read $runId]
    set new [lrange $events $seen end]
    set seen [llength $events]
    foreach e $new {
        lassign $e time kind task detail
        switch -- $kind {
            plan {dict set live $task queued}
            start {dict set live $task run; dict set started $task $time}
            end {dict set live $task [lindex $detail 0]}
            done {set child ""; set outside 0}
        }
    }
    # A child that ended with no `done`, as after a stop.
    if {$child ne "" && [catch {exec kill -0 $child}]} {set child ""}
    return $new
}

# Stops the run of now: TERM to each process of its tree.
proc panel::stop {} {
    variable child
    if {$child eq ""} return
    foreach p [dev::check::tree $child] {catch {exec kill -TERM $p}}
}

proc panel::running {} {
    variable child
    variable outside
    expr {$child ne "" || $outside}
}

# Follows the newest run when it has not ended and the panel did not
# start it: a run of ./dev check run in a terminal. Gives 1 when it does.
proc panel::adopt {} {
    variable runId
    variable seen
    variable live
    variable started
    variable outside
    set id [latest]
    if {$id eq "" || $id eq $runId} {return 0}
    set events [dev::events::read $id]
    if {![llength $events] || [lindex $events end 1] eq "done"} {return 0}
    # A record with no end and no change for 10 minutes is of a run that died.
    if {[clock milliseconds] - [lindex $events end 0] > 600000} {return 0}
    set runId $id
    set seen 0
    set live [dict create]
    set started [dict create]
    set outside 1
    return 1
}

# The log of a check: in the run of now, else in its last run.
proc panel::logOf {name} {
    variable runId
    variable live
    if {$runId ne "" && [dict exists $live $name] && [dict get $live $name] ne "queued"} {
        set path [dev::path .dev runs $runId $name.log]
    } else {
        set h [history]
        if {![dict exists $h $name]} {return ""}
        set path [dev::path .dev runs [dict get [lindex [dict get $h $name] 0] run] $name.log]
    }
    if {[catch {dev::read $path} text]} {return ""}
    return $text
}

# The branch, the head, and the areas that the branch changes.
proc panel::tree {} {
    set branch [expr {[catch {dev::git rev-parse --abbrev-ref HEAD} b] ? "?" : $b}]
    set head [expr {[catch {dev::git log -1 --format=%h\ %s} h] ? "" : $h}]
    set areas [expr {[catch {dict keys [dev::check::changedAreas origin/main]} a] ? {} : $a}]
    dict create branch $branch head $head changed $areas
}

# The trend of the times of a check, newest first: the change of the
# newest time against the median of the runs before it, such as "+12%",
# or "" with fewer than 3 runs or less than 2 s.
proc panel::trend {secs} {
    if {[llength $secs] < 3} {return ""}
    set before [lsort -real [lrange $secs 1 end]]
    set median [lindex $before [expr {[llength $before] / 2}]]
    if {$median < 2} {return ""}
    set pct [expr {round(100.0 * ([lindex $secs 0] - $median) / $median)}]
    if {abs($pct) < 5} {return "same"}
    format %+d%% $pct
}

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
