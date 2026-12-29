# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The run of the checks in lanes, for ./dev check run -jobs N (and -land,
# which runs in three lanes): N checks run at the same time.
#
# Each lane is a tree of its own at the commit of the run: the tree of
# the run, and next to it the worktrees TREE-lane2, TREE-lane3, and so
# on. So no two checks that run at the same time share zig-out or
# .dev/out: about 20 checks install into zig-out with options of their
# own. The lanes share the one Zig cache of the tree, and the run removes
# them at its end, also after a failure.
#
# The rules of the order:
#
# 1. A check and the checks that read its output (-uses) form a unit,
#    and a unit runs in one lane, in the order of the table.
# 2. The units of quick checks run first, so a run with a broken quick
#    check fails in its first minutes. Then the longest units run first,
#    so the run ends soon. The times come from the runs before
#    (GITDIR/dev-check-times.tsv); a check with no time counts 60 s.
# 3. The checks of `alone` measure time on the machine: they run at the
#    end, one after another, with no other check beside them.
# 4. At most -builds runs of zig at the same time in the whole run: a
#    program zig at the front of the PATH of each check waits for a free
#    slot, and the time that a check waits does not count against its
#    limit (dev::check::poll).
#
# A tree with changes that are not committed runs in one lane: the
# worktrees have only the commit.

namespace eval dev::check {
    # The checks that measure time on the machine, so another check
    # beside them changes their result: they run last, alone.
    variable alone {debug-jit-speed size compile-time browser browser-dsl jit-perf}
    # A check of this many seconds or less is a quick one (rule 2).
    variable quick 5
}

# The file of the times of the checks: name <tab> seconds, of the last
# run of each check. It is in the common folder of git, so each worktree
# of the repo, such as the one of a land, reads the same file.
proc dev::check::timesFile {} {
    # git gives the folder from the root of the tree, or a whole path.
    file join [file normalize [file join [dev::path] [dev::git rev-parse --git-common-dir]]] dev-check-times.tsv
}

# The times of the checks: a dict name -> seconds.
proc dev::check::readTimes {} {
    set out [dict create]
    if {[catch {dev::read [timesFile]} text]} {return $out}
    foreach line [split $text \n] {
        lassign [split $line \t] name secs
        if {$name ne "" && [string is integer -strict $secs]} {dict set out $name $secs}
    }
    return $out
}

# Adds the times of a run (a dict name -> seconds) to the file.
proc dev::check::writeTimes {new} {
    set all [dict merge [readTimes] $new]
    set text ""
    foreach name [lsort [dict keys $all]] {append text $name \t [dict get $all $name] \n}
    catch {dev::write [timesFile] $text}
}

# The units of the checks `run`, in the order of `run`: lists of checks
# that are joined by -uses (rule 1), each in the order of `run`.
proc dev::check::units {run} {
    variable checks
    set head [dict create]
    foreach n $run {dict set head $n $n}
    foreach n $run {
        foreach used [dict get $checks $n uses] {
            if {![dict exists $head $used]} continue
            set a [unitHead $head $n]
            set b [unitHead $head $used]
            if {$a ne $b} {dict set head $b $a}
        }
    }
    set out [dict create]
    foreach n $run {dict lappend out [unitHead $head $n] $n}
    dict values $out
}

proc dev::check::unitHead {head n} {
    while {[dict get $head $n] ne $n} {set n [dict get $head $n]}
    return $n
}

# The units in the order of rule 2: the units of quick checks first, in
# the order of the table, then the others, the longest first.
proc dev::check::orderUnits {units times} {
    variable quick
    set fast {}
    set slow {}
    foreach u $units {
        set sum 0
        set short 1
        foreach n $u {
            set t [expr {[dict exists $times $n] ? [dict get $times $n] : 60}]
            incr sum $t
            if {$t > $quick} {set short 0}
        }
        if {$short} {lappend fast $u} else {lappend slow [list $sum $u]}
    }
    concat $fast [lmap e [lsort -integer -decreasing -index 0 $slow] {lindex $e 1}]
}

# The program zig at the front of the PATH of each check (rule 4). It
# gets one of DEV_ZIG_COUNT slots, folders of DEV_ZIG_SLOTS that mkdir
# makes or refuses at once, and gives it back at its end. A zig that
# zig starts (DEV_ZIG_HELD) needs no slot, so it never waits for its
# own parent. A slot is free again when its process is gone, as after
# KILL, or when it has no pid for DEV_ZIG_BARE seconds, 10, as when a
# run was killed right after its mkdir. While it waits, the file DEV_ZIG_WAIT/PID stops the
# clock of the limit of the check (poll counts it while PID lives). A
# wait of more than DEV_ZIG_WAIT_MAX seconds, 30 minutes, fails.
proc dev::check::zigWrapper {} {
    return {#!/bin/sh
# The zig of a check in a lane of ./dev check run (tools/dev/check/lanes.tcl).
if [ -n "$DEV_ZIG_HELD" ] || [ -z "$DEV_ZIG_SLOTS" ]; then exec "$DEV_ZIG_REAL" "$@"; fi
mark="$DEV_ZIG_WAIT/$$"
got=""
# Before the mark: a stop while it waits leaves no mark and no slot.
trap 'rm -rf "$mark" ${got:+"$got"}; exit 143' TERM
trap 'rm -rf "$mark" ${got:+"$got"}; exit 130' INT
mkdir -p "$DEV_ZIG_WAIT" && : > "$mark"
start=$(date +%s)
while [ -z "$got" ]; do
    i=1
    while [ "$i" -le "$DEV_ZIG_COUNT" ]; do
        s="$DEV_ZIG_SLOTS/$i"
        if mkdir "$s" 2>/dev/null; then
            got=$s
            echo $$ > "$s/pid"
            break
        fi
        p=$(cat "$s/pid" 2>/dev/null)
        if [ -n "$p" ]; then
            eval "bare_$i=0"
            if ! kill -0 "$p" 2>/dev/null; then
                rm -rf "$s"
                continue
            fi
        else
            # No pid: count the seconds of this slot with none.
            eval "bare_$i=\$((\${bare_$i:-0} + 1))"
            if [ "$(eval echo \$bare_$i)" -ge "${DEV_ZIG_BARE:-10}" ]; then
                eval "bare_$i=0"
                rm -rf "$s"
                continue
            fi
        fi
        i=$((i + 1))
    done
    if [ -z "$got" ]; then
        if [ $(( $(date +%s) - start )) -ge "${DEV_ZIG_WAIT_MAX:-1800}" ]; then
            rm -f "$mark"
            echo "zig: no free slot for a build after ${DEV_ZIG_WAIT_MAX:-1800} s (DEV_ZIG_SLOTS)" >&2
            exit 1
        fi
        sleep 1
    fi
done
rm -f "$mark"
DEV_ZIG_HELD=1 "$DEV_ZIG_REAL" "$@"
code=$?
rm -rf "$got"
exit $code
}
}

# Writes the program zig of rule 4 into the folder `dir`, and gives the
# words for the environment of the checks; none when no zig is on the
# PATH.
proc dev::check::zigSlots {dir count} {
    set real [lindex [auto_execok zig] 0]
    if {$real eq ""} {return {}}
    file mkdir [file join $dir bin] [file join $dir slots] [file join $dir wait]
    set prog [file join $dir bin zig]
    dev::write $prog [zigWrapper]
    file attributes $prog -permissions 0755
    list PATH [file join $dir bin]:$::env(PATH) DEV_ZIG_REAL $real \
        DEV_ZIG_SLOTS [file join $dir slots] DEV_ZIG_COUNT $count
}

# The worktree of lane i (2 and up) of the tree `top`.
proc dev::check::laneTree {top i} {
    file join [file dirname $top] [file tail $top]-lane$i
}

# The file in the git folder of a worktree that says that a run of the
# lanes made it (makeLanes). Its .git is a file "gitdir: FOLDER".
proc dev::check::laneMark {wt} {
    if {[catch {dev::read [file join $wt .git]} text]} {return ""}
    if {![regexp {^gitdir: (.+)$} [string trim $text] -> dir]} {return ""}
    file join [file normalize [file join $wt $dir]] dev-lane
}

# True when the folder `wt` is a lane that a run made.
proc dev::check::isLane {wt} {
    set mark [laneMark $wt]
    expr {$mark ne "" && [file isfile $mark]}
}

# Takes away the worktree of a lane, as dev::land::dropTree does. A
# folder with that name that no run made stays, and the run stops.
proc dev::check::dropLane {wt} {
    if {[file exists $wt] || ![catch {file type $wt}]} {
        if {![isLane $wt]} {
            dev::fail "$wt is in the place of a lane, and no run of the lanes made it: move it away, or run with -jobs 1"
        }
        catch {dev::git worktree remove --force $wt}
        catch {file delete -force $wt}
    }
    catch {dev::git worktree prune}
}

# Makes the worktrees of the lanes 2 to n at the commit of the tree, with
# the packages of zig and the Zig cache of the tree. Gives the roots of
# the lanes, the tree of the run first.
proc dev::check::makeLanes {n} {
    set top [dev::path]
    set sha [dev::git rev-parse HEAD]
    # The Zig cache of the tree: the folder that its .zig-cache names, as
    # the worktree of a land links it to the shared cache of the repo.
    set cache [file join $top .zig-cache]
    if {![catch {file type $cache} type] && $type eq "link"} {
        set cache [file normalize [file join $top [file readlink $cache]]]
    }
    file mkdir $cache
    set roots [list $top]
    for {set i 2} {$i <= $n} {incr i} {
        set wt [laneTree $top $i]
        dropLane $wt
        dev::git worktree add -q --detach $wt $sha
        dev::write [laneMark $wt] "[pid]\n"
        # The packages that zig fetched: a package fetched again can differ
        # (dev::gate::once).
        if {[file isdirectory [file join $top zig-pkg]]} {
            catch {exec cp -a [file join $top zig-pkg] $wt/ 2>@1}
        }
        if {!([info exists ::env(ZIG_LOCAL_CACHE_DIR)] && $::env(ZIG_LOCAL_CACHE_DIR) ne "")} {
            file link -symbolic [file join $wt .zig-cache] $cache
        }
        lappend roots $wt
    }
    return $roots
}

# Runs the checks `run` in `jobs` lanes, and gives a dict: results (name
# -> ok, fail, or skip) and own (the temp folder of each check that
# started -> its name). `tmpFor` gives a new temp folder for a check.
proc dev::check::runLanes {run skip ctx jobs builds stop tmpFor} {
    variable checks
    variable alone
    set results [dict create]
    foreach n $skip {dict set results $n skip}
    set own [dict create]
    set todo [lmap n $run {if {$n in $skip} continue; set n}]
    set last [lmap n $todo {if {$n ni $alone} continue; set n}]
    set times [readTimes]
    set queue [orderUnits [units [lmap n $todo {if {$n in $last} continue; set n}]] $times]
    set roots [makeLanes $jobs]
    set zig [zigSlots [file join [dict get $ctx logs] .zig] $builds]
    set new [dict create]
    try {
        # lane -> {unit HANDLE start}: the checks left of its unit, and the
        # check that runs.
        set lanes [dict create]
        set laneOf [dict create]
        set stopped 0
        set freed 0
        while {1} {
            # A free lane gets the next unit.
            for {set i 0} {$i < $jobs} {incr i} {
                if {$stopped || ![llength $queue]} break
                if {[dict exists $lanes $i]} continue
                set queue [lassign $queue u]
                dict set lanes $i [dict create unit $u handle "" start 0]
            }
            if {![dict size $lanes]} break
            set freed 0
            dict for {i lane} $lanes {
                set h [dict get $lane handle]
                if {$h ne ""} {
                    set h [poll $h]
                    dict set lane handle $h
                    if {[dict get $h done]} {
                        set n [dict get $h name]
                        set secs [expr {[clock seconds] - [dict get $lane start]}]
                        set state [finishOne $n [dict get $h r] $secs]
                        dict set results $n $state
                        dict set new $n $secs
                        dict set lane handle ""
                        if {$state eq "fail" && $stop} {set stopped 1}
                    }
                }
                # The next check of the unit of the lane.
                while {[dict get $lane handle] eq "" && [llength [dict get $lane unit]] && !$stopped} {
                    set rest [lassign [dict get $lane unit] n]
                    dict set lane unit $rest
                    dict set laneOf $n $i
                    set why [skipReason $n $ctx $results]
                    if {$why ne ""} {
                        dev::events::emit end $n [list skip 0 $why]
                        dict set results $n skip
                        continue
                    }
                    set dir [{*}$tmpFor $n]
                    dict set own $dir $n
                    set log [file join [dict get $ctx logs] $n.log]
                    set waits [file join [dict get $ctx logs] .zig wait $n]
                    set env [list DEV_LANE [expr {$i ? "-lane[expr {$i + 1}]" : ""}] DEV_ZIG_WAIT $waits {*}$zig]
                    set c [dict replace $ctx tmp $dir lane $env]
                    dev::events::emit start $n $log
                    dict set lane start [clock seconds]
                    dict set lane handle [launch $n $log [dict get $checks $n limit] [childEnv $n $c] [lindex $roots $i] $waits]
                }
                if {[dict get $lane handle] eq "" && (![llength [dict get $lane unit]] || $stopped)} {
                    dict unset lanes $i
                    set freed 1
                } else {
                    dict set lanes $i $lane
                }
            }
            # A lane that ended its unit starts the next one at once.
            if {[dict size $lanes] && !$freed} {after 500}
        }
        # Rule 3: the checks that measure time, alone, each in the lane of
        # the check whose output it uses, else in the tree of the run.
        foreach n $last {
            if {$stopped} break
            set i 0
            foreach used [dict get $checks $n uses] {
                if {[dict exists $laneOf $used]} {set i [dict get $laneOf $used]}
            }
            set dir [{*}$tmpFor $n]
            dict set own $dir $n
            set env [list DEV_LANE [expr {$i ? "-lane[expr {$i + 1}]" : ""}]]
            set start [clock seconds]
            set state [runOne $n [dict replace $ctx tmp $dir lane $env root [lindex $roots $i]] $results]
            dict set results $n $state
            if {$state ne "skip"} {dict set new $n [expr {[clock seconds] - $start}]}
            if {$state eq "fail" && $stop} {set stopped 1}
        }
    } finally {
        foreach wt [lrange $roots 1 end] {dropLane $wt}
        writeTimes $new
    }
    # A skip comes from the programs of the host (skipReason), the same in
    # one lane or in three. A check that ran before and skips now is
    # named, so a change of the host does not hide a check.
    dict for {n state} $results {
        if {$state eq "skip" && $n ni $skip && [dict exists $times $n]} {
            dev::events::emit note $n "note: $n skips here, and an earlier run ran it"
        }
    }
    dict create results $results own $own
}
