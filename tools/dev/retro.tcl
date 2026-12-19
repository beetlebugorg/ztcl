# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev retro: one proposal from the numbers of the work since the last
# retro (ztcl#2523). It reads the events of the lander (the GREEN and RED
# of the gate, and the SKIP of a land with the reason), the ledger rows,
# the review marks, and the cost file of `ztcl code`. It writes one
# proposal: the first rule below that the numbers meet, with the numbers.
# It also names the command of `ztcl code` with the most output.
#
#   1. A RED of the gate: a check of the land that would have caught it.
#   2. A reason of SKIP that 3 or more lands hit: a step for the worker
#      before the push.
#   3. A reviewer with 5 or more marked findings and a true rate under
#      50%: a smaller part for it in the reviews.
#   4. A median of 2 or more failed checks before a green land: a
#      `./dev land -dry` before each push.
#
# A proposal changes nothing. The owner approves it, and it lands as
# code. The retro keeps the line count of the events log at its run in
# WORK/retro-mark, so each run reads only the new events, and writes its
# text to WORK/retro/DAY.md.
#
#   ./dev retro            the proposal of the events since the last retro
#   ./dev retro -all       of the whole events log; the mark stays
#   ./dev retro -issue     also files the tool with the most output as an
#                          issue with no milestone, once (#2525)

namespace eval dev::retro {}

# The counts of the events of the lines LINES: a dict with red (a list of
# {repo text}), skips (reason -> count), lands (count).
proc dev::retro::events {lines} {
    set red {}
    set skips [dict create]
    set lands 0
    foreach l $lines {
        if {[regexp {^\d\d:\d\d RED (\S+) \S+ \d+ (.*)$} $l - repo text]} {
            lappend red [list $repo $text]
        } elseif {[regexp {^\d\d:\d\d SKIP \S+ \S+ \((.*)\)$} $l - why]} {
            # The reasons that only wait are no fault of the work.
            if {[regexp {^docs run (started|pending)$|^freeze|^hold} $why]} continue
            regsub {\m[0-9a-f]{7,40}\M} $why SHA why
            dict incr skips $why
        } elseif {[regexp {^\d\d:\d\d LANDED } $l]} {
            incr lands
        }
    }
    dict create red $red skips $skips lands $lands
}

# The proposal of the counts EV, the ledger rows ROWS, and the review
# rows REVIEWS ({name model fixed false skipped} each): one line of text
# and the numbers, or "" when no rule holds.
proc dev::retro::propose {ev rows reviews} {
    set red [dict get $ev red]
    if {[llength $red]} {
        # The most common cause: the repository and the text of the
        # failure, with each commit as SHA.
        set by [dict create]
        foreach r $red {
            lassign $r repo text
            regsub -all {\m[0-9a-f]{7,40}\M} $text SHA text
            dict incr by [list $repo [string trimright $text ", "]]
        }
        set top ""
        set n 0
        dict for {k c} $by { if {$c > $n} { set top $k; set n $c } }
        lassign $top repo text
        return "The gate went red [llength $red] time(s) after a green land; the most common, $n time(s) in $repo: \"$text\". Proposal: add the check of that step to the checks of the land for the area of the change, so the lander stops it before main."
    }
    set top ""
    set n 0
    dict for {why c} [dict get $ev skips] {
        if {$c > $n} { set top $why; set n $c }
    }
    if {$n >= 3} {
        return "$n lands stopped with \"$top\" (of [dict get $ev lands] lands). Proposal: run this step on the host of the worker before the push of land/NAME (./dev land -dry), and make ./dev land -dry fail on it."
    }
    set by [dict create]
    foreach r $reviews {
        lassign $r name model fixed false
        set k "$name $model"
        lassign [expr {[dict exists $by $k] ? [dict get $by $k] : {0 0}}] a b
        dict set by $k [list [incr a $fixed] [incr b $false]]
    }
    dict for {k v} $by {
        lassign $v a b
        if {$a + $b >= 5 && 2 * $a < $a + $b} {
            return "The reviewer $k was right in $a of [expr {$a + $b}] findings ([expr {round(100.0 * $a / ($a + $b))}]%). Proposal: give its reviews to another reviewer or model, or only the kinds of change where it was right."
        }
    }
    set failed [lmap r $rows {set x [dict get $r failed]; if {![string is entier -strict $x]} continue; set x}]
    if {[llength $failed]} {
        set m [lindex [lsort -integer $failed] [expr {[llength $failed] / 2}]]
        if {$m >= 2} {
            return "The median land failed $m checks before its green land ([llength $failed] lands). Proposal: make ./dev land -dry a step of each worker before the push of land/NAME."
        }
    }
    return ""
}

# The command of `ztcl code` with the most bytes of output in the cost
# file PATH since SINCE: "NAME BYTES RUNS", or "".
proc dev::retro::topTool {path since} {
    set d [dev::ledger::costs $path $since]
    set best ""
    set bb -1
    dict for {w v} $d {
        lassign $v c b
        if {$b > $bb} { set best "$w $b $c"; set bb $b }
    }
    return $best
}

# The title of the issue of the cost of the command W of `ztcl code`.
proc dev::retro::toolTitle {w} { return "Tool cost: ztcl code $w prints too much" }

# The body of that issue, in the fields of the Idea form, with the numbers.
proc dev::retro::toolBody {w b c} {
    set per [expr {$c ? $b / $c : 0}]
    return "### The problem\n\n`ztcl code $w` printed $b bytes in $c runs in the last day, $per bytes a run (about [expr {$per / 4}] tokens). It is the command of `ztcl code` with the most output (`./dev ledger tools`).\n\n### The Tcl surface\n\nA shorter default output of `ztcl code $w`, with an option for the full output.\n\n### What it must not break\n\nThe facts that an agent needs from `$w` stay in the default output.\n\n### Size\n\nSmall.\n\n_Filed by `./dev retro -issue` (#2525)._"
}

# Files the issue of the command W, unless an open issue has its title.
# Gives one line for the text of the retro.
proc dev::retro::fileTool {w b c} {
    set title [toolTitle $w]
    if {[catch {exec gh issue list --state open --search "\"$title\" in:title" --json title -q {.[].title}} got]} {
        return "The issue of the tool was not filed: [lindex [split $got \n] 0]\n"
    }
    if {$title in [split $got \n]} { return "An open issue has the title \"$title\".\n" }
    if {[catch {exec gh issue create --title $title --label idea --body [toolBody $w $b $c]} url]} {
        return "The issue of the tool was not filed: [lindex [split $url \n] 0]\n"
    }
    return "Filed: $url\n"
}

dev::command retro {
    One proposal from the numbers of the work since the last retro.
}

dev::sub retro "" {
    Print one proposal from the events of the lander, the ledger, the
    review marks, and the cost of the tools since the last retro, and
    write it to WORK/retro/DAY.md. A proposal changes nothing.
} {
    -all flag "read the whole events log, and keep the mark"
    -issue flag "file the tool with the most output as an issue, with no milestone (#2525)"
} {
    set log [dev::lander::setting events]
    set lines [expr {[file exists $log] ? [split [string trimright [dev::read $log] \n] \n] : {}}]
    set markFile [dev::lander::workFile retro-mark]
    set from 0
    if {!$all && [file exists $markFile]} {
        set from [string trim [dev::read $markFile]]
        if {![string is entier -strict $from] || $from > [llength $lines]} { set from 0 }
    }
    set since [expr {[clock seconds] - 86400}]
    set rows [lmap r [dev::ledger::rows] {if {[dict get $r time] < $since} continue; set r}]
    set reviews {}
    set rf [dev::ledger::reviewStore]
    if {[file exists $rf]} {
        foreach l [split [dev::read $rf] \n] {
            lassign [split $l \t] t - - name model fixed false skipped
            if {[string is entier -strict $t] && $t >= $since} { lappend reviews [list $name $model $fixed $false $skipped] }
        }
    }
    set ev [dev::retro::events [lrange $lines $from end]]
    set p [dev::retro::propose $ev $rows $reviews]
    if {$p eq ""} { set p "No rule holds: no red gate, no reason of a skip at 3 lands, no reviewer under 50%, and a median of under 2 failed checks." }
    set text "Retro [clock format [clock seconds] -format {%Y-%m-%d %H:%M}]: [dict get $ev lands] lands, [llength [dict get $ev red]] red gates.\n\n$p\n"
    set g ""
    catch {set g [exec git rev-parse --git-common-dir]}
    if {$g ne ""} {
        set t [dev::retro::topTool [file join $g ztcl-code cost.tsv] $since]
        if {$t ne ""} {
            lassign $t w b c
            append text "\nThe tool with the most output: ztcl code $w, $b bytes in $c runs.\n"
            if {$issue} { append text [dev::retro::fileTool $w $b $c] }
        }
    }
    puts -nonewline $text
    file mkdir [dev::lander::workFile retro]
    dev::write [dev::lander::workFile retro [clock format [clock seconds] -format %Y-%m-%d].md] $text
    if {!$all} { dev::write $markFile [llength $lines]\n }
}
