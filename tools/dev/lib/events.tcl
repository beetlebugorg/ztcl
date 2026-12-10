# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The record of a run of the dev tool (docs/dev/dev-tool.md).
#
# Each run that does work (./dev check run, ./dev suite run) has a folder
# .dev/runs/ID/ with the log of each task and a file events.tsv. The
# file has one line for each event, in the order of the events:
#
#   TIME-MS <tab> KIND <tab> TASK <tab> DETAIL
#
# The kinds:
#
#   run     the start of the run: TASK is the command, DETAIL its arguments
#   plan    a task of the run: TASK is its name, DETAIL its group
#   start   a task starts: DETAIL is the path of its log
#   end     a task ends: DETAIL is "STATE SECONDS REASON", where STATE is
#           ok, fail, or skip
#   note    a line for the reader: DETAIL is the text
#   done    the end of the run: DETAIL is "OK FAILED SKIPPED"
#
# The file .dev/runs/latest has the ID of the newest run. A front end
# (the log of ./dev, ./dev tui, ./dev gui) reads the events of a run as
# they come, so it shows a run that another front end started.
#
# The log front end is built in: each event prints one line when the
# run has `-ui log`.

namespace eval dev::events {
    variable dir ""
    variable fh ""
    variable ui log
}

# Starts the record of a run, and gives its folder.
proc dev::events::start {command argv front} {
    variable dir
    variable fh
    variable ui
    set ui $front
    set id [clock format [clock seconds] -format %Y%m%d-%H%M%S]-[pid]
    set dir [dev::path .dev runs $id]
    file mkdir $dir
    set fh [open [file join $dir events.tsv] w]
    fconfigure $fh -encoding utf-8 -buffering line
    dev::write [dev::path .dev runs latest] $id\n
    emit run $command $argv
    return $dir
}

# The folder of the run, for its logs.
proc dev::events::dir {} {
    variable dir
    return $dir
}

# Records one event, and prints its line in the log front end.
proc dev::events::emit {kind task {detail ""}} {
    variable fh
    variable ui
    if {$fh ne ""} {
        puts $fh [join [list [clock milliseconds] $kind $task [string map {\t " " \n " "} $detail]] \t]
    }
    if {$ui eq "log"} {
        set line [logLine $kind $task $detail]
        if {$line ne ""} {puts $line}
    }
}

# The line of the log front end for one event, or "" for none.
proc dev::events::logLine {kind task detail} {
    switch -- $kind {
        end {
            set reason [lassign $detail state secs]
            switch -- $state {
                ok {return [format "ok    %-16s %s s" $task $secs]}
                skip {return [format "skip  %-16s %s" $task [join $reason]]}
                default {return [string trimright [format "FAIL  %-16s %s s   %s" $task $secs [join $reason]]]}
            }
        }
        note {return $detail}
    }
    return ""
}

# Ends the record of a run.
proc dev::events::finish {ok failed skipped} {
    variable fh
    emit done "" [list $ok $failed $skipped]
    close $fh
    set fh ""
}

# The events of a run as a list of {time kind task detail}: the newest
# run with no ID.
proc dev::events::read {{id ""}} {
    if {$id eq ""} {
        if {[catch {string trim [dev::read [dev::path .dev runs latest]]} id]} {return {}}
    }
    set path [dev::path .dev runs $id events.tsv]
    if {![file exists $path]} {return {}}
    lmap line [split [dev::read $path] \n] {
        if {$line eq ""} continue
        split $line \t
    }
}

# The IDs of the runs, the newest first.
proc dev::events::runs {} {
    lsort -decreasing [lmap d [glob -nocomplain -types d -directory [dev::path .dev runs] *] {file tail $d}]
}
