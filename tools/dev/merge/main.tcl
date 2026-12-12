# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The parts of ./dev merge (tools/dev/merge.tcl) around the run of the
# checks: the Zig cache of a worktree, the states of a run, the run of
# the failed checks on main, and the text of the comment.

# Links the Zig cache of the merges into a worktree: a link where the
# host allows one, else the variable of Zig and a folder of its own for
# the tools that write there.
proc dev::merge::linkCache {wt cache} {
    if {[catch {file link -symbolic [file join $wt .zig-cache] $cache}]} {
        set ::env(ZIG_LOCAL_CACHE_DIR) $cache
        file mkdir [file join $wt .zig-cache]
    }
}

proc dev::merge::dropTree {wt} {
    if {![file exists $wt]} return
    catch {dev::git worktree remove --force $wt}
    file delete -force $wt
    catch {dev::git worktree prune}
}

# The state of each check in the lines of a run: name -> ok, fail, or
# skip. A timeout is a fail.
proc dev::merge::states {lines} {
    set out [dict create]
    foreach line $lines {
        if {[regexp {^(ok|FAIL|skip|timeout)\s+(\S+)} $line - state name]} {
            dict set out $name [dict get {ok ok FAIL fail skip skip timeout fail} $state]
        }
    }
    return $out
}

# The state of the checks `names` on main at the commit `base`, as a
# dict: name -> ok, fail, or skip. The file GITDIR/dev-merge/main-BASE.tsv
# keeps the states, so each check runs at most once for each commit of
# main. The run is in the worktree GITDIR/dev-merge/wt-main.
proc dev::merge::onMain {dir base names cache wrap dev} {
    set f [file join $dir main-$base.tsv]
    foreach old [glob -nocomplain -directory $dir main-*.tsv] {
        if {$old ne $f} {file delete $old}
    }
    set known [dict create]
    if {[file exists $f]} {
        foreach line [split [dev::read $f] \n] {
            if {[llength $line] == 2} {dict set known {*}$line}
        }
    }
    set todo [lmap n $names {if {[dict exists $known $n]} continue; set n}]
    if {[llength $todo]} {
        puts "merge: run [join $todo {, }] on main [string range $base 0 9]"
        set wt [file join $dir wt-main]
        try {
            dropTree $wt
            dev::git worktree add -q --detach $wt $base
            linkCache $wt $cache
            lassign [stream $wt "${wrap}zig build"] code lines
            # With no build of main, only the build fails there: the
            # other checks have no state, and they stop the merge.
            set got [dict create build fail]
            if {$code == 0} {set got [states [lindex [stream $wt "${wrap}$dev check run $todo"] 1]]}
            foreach n $todo {
                dict set known $n [expr {[dict exists $got $n] ? [dict get $got $n] : "none"}]
                dev::write $f "$n [dict get $known $n]\n" a
            }
        } finally {
            dropTree $wt
        }
    }
    dict filter $known script {n -} {expr {$n in $names}}
}

# The text of the comment: a row for each check of the run.
proc dev::merge::comment {pr result base tries secs lines onMain} {
    set rows {}
    set notes {}
    foreach line $lines {
        if {[regexp {^(ok|FAIL|fail|skip|timeout)\s+(\S+)\s+(.*)$} $line - state name rest]} {
            set time [expr {[regexp {^(\d+) s} $rest - s] ? "$s s" : ""}]
            set why [string trim [regsub {^\d+ s\s*} $rest ""]]
            set state [string tolower $state]
            if {$name in $onMain} {set state "fail, on main too"}
            lappend rows "| $name | $state | $time | [string map {| /} $why] |"
        } elseif {[regexp {^(later:|check:|merge:)} $line]} {
            lappend notes $line
        }
    }
    set text "`./dev merge $pr`: **$result**, on main [string range $base 0 9], in [expr {$secs / 60}] min [expr {$secs % 60}] s"
    if {$tries > 1} {append text " ($tries runs: main moved)"}
    append text "\n\n| Check | State | Time | Note |\n|---|---|---|---|\n[join $rows \n]\n"
    if {[llength $notes]} {append text "\n[join $notes \n]\n"}
    if {[llength $onMain]} {
        append text "\nThese checks fail on main too, so they do not stop the merge: [join $onMain {, }].\n"
    }
    return $text
}
