# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev coord: the rules of the coordinator as code (ztcl#2408,
# jcode#41). A coordinator, such as an agent of jcode, runs
# `./dev coord tick` in a loop and carries out the actions that it gives.
# Most events need no model: only the action `wake` needs a decision.
#
#   ./dev coord tick    the actions for the new lines of the events log
#   ./dev coord tools   the tools of a coordinator agent, as a dict
#
# tick keeps its place in the events log in WORK/coord-offset, and its
# record of the workers that need items in WORK/coord-short. It gives one
# action on each line, as a Tcl list:
#
#   send WORKER TEXT   tell a worker about its work, such as a skip
#   wake TEXT          a decision for the coordinator, such as a red main
#
# The rules, for each kind of event:
#
#   SKIP     a wait for a Docs run: nothing. Another reason: send to the
#            worker whose queue has the issue of the branch, else wake.
#   LANDED   for each issue that the land closes, the queue moves on
#            (./dev queue sync), and the worker gets its next item.
#   RED      wake: a fix of main goes to a worker.
#   ERROR    wake.
#   GREEN, GATE, GONE, QUEUE: nothing.
#
# After the events, each worker with fewer than two items gives a wake,
# once until it has two items again. The workers of the key `platform` of
# the settings get no such wake: they take only work that needs their
# platform, so an empty queue is their normal state.

namespace eval dev::coord {}

# The number of the issue of a branch: land/2376-sdk-target -> 2376.
proc dev::coord::issueOfBranch {branch} {
    if {[regexp {^land/(?:fix-)?([0-9]+)(?:-|$)} $branch -> n]} { return $n }
    return ""
}

# The worker whose queue has the issue REPO#N, else "".
proc dev::coord::workerOf {q repo n} {
    dict for {w rec} $q {
        foreach item [dict get $rec items] {
            if {[lindex $item 0] eq "$repo#$n"} { return $w }
        }
    }
    return ""
}

# The new lines of the events log since the last tick.
proc dev::coord::newLines {} {
    set log [dev::lander::setting events]
    set offFile [dev::lander::workFile coord-offset]
    set off 0
    if {[file exists $offFile]} { set off [string trim [dev::read $offFile]] }
    if {![file exists $log]} { return {} }
    set size [file size $log]
    # A shorter log is a new log.
    if {$off > $size} { set off 0 }
    set f [open $log rb]
    seek $f $off
    set text [encoding convertfrom utf-8 [read $f]]
    close $f
    # Only whole lines: a line that a writer has not ended waits.
    set end [string last \n $text]
    if {$end < 0} { return {} }
    set text [string range $text 0 $end]
    dev::write $offFile [expr {$off + [string length [encoding convertto utf-8 $text]]}]\n
    # A writer on Windows ends a line with CR LF: the CR is no part of it.
    lmap line [split [string trimright $text \n] \n] {string trimright $line \r}
}

# The actions of one line of the events log.
proc dev::coord::rule {q line} {
    if {![regexp {^\d\d:\d\d (\S+) (\S+) ?(.*)$} $line -> kind repo rest]} { return {} }
    switch -- $kind {
        SKIP {
            if {![regexp {^(\S+) \((.*)\)$} $rest -> branch why]} { return [list [list wake "skip: $repo $rest"]] }
            if {[string match "docs run started*" $why] || [string match "docs run pending*" $why]} { return {} }
            set n [issueOfBranch $branch]
            set w [expr {$n eq "" ? "" : [workerOf $q $repo $n]}]
            set text "$branch of $repo is skipped: $why. Fix it on the branch, then push it again."
            if {$w eq ""} { return [list [list wake "No worker owns $branch: $text"]] }
            return [list [list send $w $text]]
        }
        LANDED {
            set out {}
            foreach n [lrange $rest 1 end] {
                if {![string is digit -strict $n]} continue
                set w [workerOf $q $repo $n]
                if {$w ne ""} { lappend out [list landed $w $repo $n [lindex $rest 0]] }
            }
            return $out
        }
        RED { return [list [list wake "main of $repo is red: $rest"]] }
        ERROR { return [list [list wake "error of $repo: $rest"]] }
        default { return {} }
    }
}

# The text of the next item of a worker, or "" when it has none.
proc dev::coord::nextText {q w} {
    set items [dict get $q $w items]
    if {![llength $items]} { return "" }
    return "Your now item is [lindex $items 0][expr {[llength $items] > 1 ? ", then [lindex $items 1]" : ""}]."
}

proc dev::coord::tick {} {
    set lines [newLines]
    set out {}
    set synced 0
    foreach line $lines {
        foreach a [rule [dev::queue::load] $line] {
            if {[lindex $a 0] ne "landed"} { lappend out $a; continue }
            lassign $a - w repo n sha
            # The land closes the issue: the queue moves on.
            if {!$synced} {
                catch {exec sh [file join [dev::path] dev] queue sync >@ stderr 2>@1}
                set synced 1
            }
            set q [dev::queue::load]
            set text "$repo#$n landed in $sha."
            if {[dict exists $q $w]} {
                set next [nextText $q $w]
                if {$next ne ""} { append text " $next" }
            }
            lappend out [list send $w $text]
        }
    }
    # The workers with fewer than two items: one wake until they have two.
    set rec [dev::lander::workFile coord-short]
    set before [expr {[file exists $rec] ? [string trim [dev::read $rec]] : {}}]
    set now {}
    set platform {}
    catch {set platform [dev::lander::setting platform]}
    dict for {w r} [dev::queue::load] {
        if {$w in $platform} continue
        if {[llength [dict get $r items]] < 2} { lappend now $w }
    }
    foreach w $now {
        if {$w ni $before} { lappend out [list wake "$w has fewer than two items: give it work."] }
    }
    dev::write $rec $now\n
    return $out
}

# The tools of a coordinator agent: name -> {description args argv}. Each
# argument has a pattern that its value must match; argv is run with no
# shell, with each $NAME replaced by the value of the argument NAME.
proc dev::coord::tools {} {
    set word {^[A-Za-z0-9_.#/-]{1,80}$}
    set repo {^[a-z0-9-]{1,40}$}
    dict create \
        queue_show [list description "The queue of each worker: the now item, the next item, and the note." \
            args {} argv {./dev queue}] \
        queue_add [list description "Put an item at the end of the queue of a worker." \
            args [list worker $word item $word] argv {./dev queue add $worker $item}] \
        queue_first [list description "Put an item before the now item of a worker: it becomes the now item." \
            args [list worker $word item $word] argv {./dev queue first $worker $item}] \
        queue_done [list description "The now item of a worker is done: its next item becomes the now item." \
            args [list worker $word] argv {./dev queue done $worker}] \
        queue_drop [list description "Take an item out of the queue of a worker." \
            args [list worker $word item $word] argv {./dev queue drop $worker $item}] \
        lander_check [list description "The basic checks of the lander on a range BASE..TIP of a repository." \
            args [list repo $repo base $word tip $word] argv {./dev lander check $repo $base $tip}] \
        lander_dry [list description "What a pass of the lander would do on a repository now." \
            args [list repo $repo] argv {./dev lander once $repo -dry}]
}

dev::command coord {
    The rules of the coordinator: the actions of new events, and the tools.
}

dev::sub coord tick {
    The actions for the new lines of the events log: one Tcl list on each
    line, "send WORKER TEXT" or "wake TEXT".
} {
} {
    foreach a [dev::coord::tick] { puts $a }
}

dev::sub coord tools {
    The tools of a coordinator agent: a dict of name -> {description args
    argv}.
} {
} {
    dict for {name t} [dev::coord::tools] { puts [list $name $t] }
}
