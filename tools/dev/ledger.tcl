# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev ledger: one row of numbers for each land (ztcl#2520), so that a
# change of the process or of a tool shows in the time and the cost of
# the work.
#
#   ./dev ledger                  a summary for each day
#   ./dev ledger -week            a summary for each week
#   ./dev ledger -json            the rows as JSON
#   ./dev ledger tools            the commands of `ztcl code` by cost (#2521)
#   ./dev ledger reviews          the reviewers by the true rate (#2522)
#   ./dev ledger mark BRANCH      before the push of land/NAME: the numbers
#                                 of the worker as the ref refs/ledger/NAME
#
# The numbers of a land come from two hosts. On the host of the worker,
# ./dev start N writes the start time to .git/dev-start/N, and ./dev
# ledger mark pushes a commit with an empty tree whose message is one
# line: the start, the id of the model, the count of tool calls, and the
# tokens, each a number or "-" (the model an id). On the host of the
# lander, the pass reads that ref after the push to main, as data of 4
# fields, writes the row to WORK/ledger.tsv, and deletes the ref of the
# branch that it landed. A missing or a bad ref gives empty fields: it
# never stops or delays a land. The row has no host and no user name.
#
# A row: the time of the land, the repository, the commit of main, the
# branch, the issues, the model, the wall time in seconds from ./dev
# start, the tool calls, the tokens, and the count of failed checks of
# the lander before the green land. The rework, the later commits of main
# with a line "Fixes main:" that names the commit, counts when the ledger
# prints.

namespace eval dev::ledger {}

dev::command ledger {
    The ledger of the lands: one row of numbers for each land.
}

# The file of the start time of issue `n` in the git folder of the
# current repository, shared by its worktrees.
proc dev::ledger::startFile {n} {
    file join [exec git rev-parse --path-format=absolute --git-common-dir] dev-start $n
}

# Writes the start time of issue `n`, unless the work on it started before.
proc dev::ledger::noteStart {n} {
    set f [startFile $n]
    if {[file exists $f]} return
    file mkdir [file dirname $f]
    dev::write $f [clock seconds]\n
}

# The fields of the text of a ref: a dict start model calls tokens, with
# "" for "-", or "" when the text is not one line of 4 such fields.
proc dev::ledger::parse {text} {
    set text [string trim $text]
    if {[string first \n $text] >= 0} { return "" }
    set f [split $text " "]
    if {[llength $f] != 4} { return "" }
    lassign $f start model calls tokens
    foreach n [list $start $calls $tokens] {
        if {$n ne "-" && ![regexp {^[0-9]{1,15}$} $n]} { return "" }
    }
    if {$model ne "-" && ![regexp {^[A-Za-z0-9._:-]{1,64}$} $model]} { return "" }
    set d [dict create]
    foreach k {start model calls tokens} v [list $start $model $calls $tokens] {
        dict set d $k [expr {$v eq "-" ? "" : $v}]
    }
    return $d
}

proc dev::ledger::store {} { dev::lander::workFile ledger.tsv }

# The issues that the commits of `range` name in the work tree `wt`.
proc dev::ledger::issuesIn {wt range} {
    set text [exec git -C $wt log --format=%B $range]
    set out {}
    foreach {- n} [regexp -all -inline -nocase {\m(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?|part of)\s+#(\d+)\M} $text] {
        if {$n ni $out} { lappend out $n }
    }
    lsort -integer $out
}

# Writes the row of the branch `name` that the pass landed as the commit
# `sha` of main, from `base`, the main of before. Each step that fails
# gives an empty field: the land does not wait for the ledger.
proc dev::ledger::record {wt repo name base sha} {
    set issues ""
    catch { set issues [join [issuesIn $wt $base..origin/$name] ,] }
    set d [dict create start "" model "" calls "" tokens ""]
    set ref refs/ledger/$name
    if {![catch {exec git -C $wt ls-remote -q --exit-code origin $ref}]} {
        if {![catch {exec git -C $wt fetch -q origin $ref 2>@1}]
                && ![catch {exec git -C $wt log -1 --format=%B FETCH_HEAD} text]} {
            set p [parse $text]
            if {$p ne ""} { set d $p }
        }
        catch {exec git -C $wt push -q origin :$ref 2>@1}
    }
    set now [clock seconds]
    set wall [expr {[dict get $d start] ne "" && [dict get $d start] <= $now ? $now - [dict get $d start] : ""}]
    set failed 0
    set seen [dev::lander::workFile skipped-$repo]
    if {[file exists $seen]} {
        foreach l [split [dev::read $seen] \n] {
            if {[string match "$name@*" $l]} { incr failed }
        }
    }
    set row [list $now $repo $sha $name $issues [dict get $d model] $wall [dict get $d calls] [dict get $d tokens] $failed]
    dev::write [store] [join $row \t]\n a
    catch {
        foreach r [reviewsIn [exec git -C $wt log --format=%B $base..origin/$name]] {
            dev::write [reviewStore] [join [list $now $repo $sha {*}$r] \t]\n a
        }
    }
}

# The reviews of a land (#2522). A commit that a review agent checked has
# the line `Reviewer: NAME MODEL` and the line `Review: F1 fixed, F2
# false, F3 skipped`, with one mark for each finding of the review. Gives
# a list of {reviewer model fixed false skipped}, one for each Reviewer
# line, with the counts of the Review line after it.
proc dev::ledger::reviewsIn {text} {
    set out {}
    set who ""
    foreach line [split $text \n] {
        if {[regexp {^Reviewer:\s+(\S+)\s+(\S+)\s*$} $line - name model]} {
            if {$who ne ""} { lappend out [list {*}$who 0 0 0] }
            set who [list $name $model]
        } elseif {$who ne "" && [regexp {^Review:\s+(.*)$} $line - marks]} {
            set n [dict create fixed 0 false 0 skipped 0]
            foreach {- f k} [regexp -all -inline {\m(F\d+)\s+(fixed|false|skipped)\M} $marks] { dict incr n $k }
            lappend out [list {*}$who [dict get $n fixed] [dict get $n false] [dict get $n skipped]]
            set who ""
        }
    }
    if {$who ne ""} { lappend out [list {*}$who 0 0 0] }
    return $out
}

# The file of the review rows of the lander: the time, the repository,
# the commit of main, the reviewer, the model, and the counts.
proc dev::ledger::reviewStore {} { dev::lander::workFile reviews.tsv }

# The warning of a branch with a review and no marks: the text of its
# commits has a Reviewer line with no Review line after it. "" if none.
proc dev::ledger::reviewWarning {text} {
    foreach r [reviewsIn $text] {
        lassign $r name model fixed false skipped
        if {$fixed + $false + $skipped == 0} {
            return "the review of $name ($model) has no line \"Review: F1 fixed, F2 false, ...\""
        }
    }
    return ""
}

# The rows of the ledger: a list of dicts.
proc dev::ledger::rows {} {
    set f [store]
    if {![file exists $f]} { return {} }
    set out {}
    foreach l [split [dev::read $f] \n] {
        if {$l eq ""} continue
        set v [split $l \t]
        if {[llength $v] != 10} continue
        set d [dict create]
        foreach k {time repo sha branch issues model wall calls tokens failed} x $v { dict set d $k $x }
        lappend out $d
    }
    return $out
}

# The count of the commits of `commits` (sha -> message) with a line
# "Fixes main:" that names the commit `sha`.
proc dev::ledger::rework {commits sha} {
    set n 0
    set short [string range $sha 0 6]
    dict for {c msg} $commits {
        if {[regexp -line "^Fixes main:.*\\m$short" $msg]} { incr n }
    }
    return $n
}

# The commits of main of each repository of the rows with a "Fixes main:"
# line: repo -> {sha message ...}. A repository with no checkout gives none.
proc dev::ledger::fixes {rows} {
    set out [dict create]
    foreach r $rows {
        set repo [dict get $r repo]
        if {[dict exists $out $repo]} continue
        dict set out $repo {}
        if {[catch {dev::lander::checkout $repo} src]} continue
        if {[catch {exec git -C $src log --format=%H%x01%B%x02 --grep=^Fixes\ main: origin/main} text]} continue
        set m {}
        foreach e [split $text \x02] {
            set e [string trim $e]
            if {$e eq ""} continue
            lassign [split $e \x01] h body
            lappend m $h $body
        }
        dict set out $repo $m
    }
    return $out
}

proc dev::ledger::median {xs} {
    set xs [lsort -integer $xs]
    set n [llength $xs]
    if {!$n} { return "" }
    if {$n % 2} { return [lindex $xs [expr {$n / 2}]] }
    expr {([lindex $xs [expr {$n / 2 - 1}]] + [lindex $xs [expr {$n / 2}]]) / 2}
}

proc dev::ledger::hm {s} {
    if {$s eq ""} { return - }
    format %d:%02d [expr {$s / 3600}] [expr {$s % 3600 / 60}]
}

# The summary of the rows for each period: lands, the median wall time,
# the tool calls, the tokens, the failed checks, and the rework.
proc dev::ledger::summary {rows fixes fmt} {
    set periods [dict create]
    foreach r $rows {
        dict lappend periods [clock format [dict get $r time] -format $fmt -gmt 1] $r
    }
    set out [list [format %-10s%6s%8s%8s%12s%8s%8s period lands wall calls tokens failed rework]]
    foreach p [lsort [dict keys $periods]] {
        set walls {}; set calls 0; set tokens 0; set failed 0; set rw 0
        foreach r [dict get $periods $p] {
            if {[dict get $r wall] ne ""} { lappend walls [dict get $r wall] }
            foreach k {calls tokens failed} { if {[dict get $r $k] ne ""} { incr $k [dict get $r $k] } }
            incr rw [rework [dict get $fixes [dict get $r repo]] [dict get $r sha]]
        }
        lappend out [format %-10s%6d%8s%8d%12d%8d%8d $p [llength [dict get $periods $p]] [hm [median $walls]] $calls $tokens $failed $rw]
    }
    join $out \n
}

proc dev::ledger::json {rows fixes} {
    set out {}
    foreach r $rows {
        set fields {}
        foreach k {time repo sha branch issues model wall calls tokens failed} {
            set v [dict get $r $k]
            lappend fields [format {"%s":%s} $k [expr {[string is integer -strict $v] && $k ni {sha branch issues model repo} ? $v : "\"[string map {\\ \\\\ \" \\\"} $v]\""}]]
        }
        lappend fields [format {"rework":%d} [rework [dict get $fixes [dict get $r repo]] [dict get $r sha]]]
        lappend out "{[join $fields ,]}"
    }
    return "\[[join $out ,]\]"
}

dev::sub ledger "" {
    Print the ledger of the lands: a summary for each day, or each week.
} {
    -week flag "a summary for each week"
    -json flag "the rows as JSON, with the rework of each one"
} {
    set rows [dev::ledger::rows]
    set fixes [dev::ledger::fixes $rows]
    if {$json} { puts [dev::ledger::json $rows $fixes]; return }
    puts [dev::ledger::summary $rows $fixes [expr {$week ? "%G-W%V" : "%Y-%m-%d"}]]
}

# The tool calls, the tokens, and the model of a session log of Claude
# Code (one JSON object for each line): a dict, "" for a missing number.
proc dev::ledger::sessionLog {path} {
    set d [dict create calls "" tokens "" model ""]
    if {$path eq "" || ![file isfile $path]} { return $d }
    set text [dev::read $path]
    dict set d calls [regexp -all {"type":\s*"tool_use"} $text]
    set t 0
    foreach k {input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens} {
        foreach {- n} [regexp -all -inline "\"$k\":\\s*(\[0-9\]+)" $text] { incr t $n }
    }
    dict set d tokens $t
    set models [regexp -all -inline {"model":\s*"([A-Za-z0-9._:-]{1,64})"} $text]
    if {[llength $models]} { dict set d model [lindex $models end] }
    return $d
}

dev::sub ledger mark {
    Push the numbers of the worker for the branch BRANCH (land/NAME) as
    the ref refs/ledger/NAME of origin: the start time of ./dev start,
    the model, the tool calls, and the tokens. Run it before the push of
    the branch. A number that it cannot find is "-".
} {
    branch  ""  "the branch, such as land/fix-x"
    -n      ""  "the issue of the start time (default: the first #N of the commits of the branch)"
    -model  ""  "the id of the model (default: the last one of the session log)"
    -calls  ""  "the count of tool calls (default: from the session log)"
    -tokens ""  "the tokens (default: from the session log)"
    -log    ""  "the session log of Claude Code (a .jsonl file)"
} {
    if {![string match land/* $branch]} { dev::fail "give the branch land/NAME" }
    if {$n eq "" && ![catch {exec git log --format=%B origin/main..HEAD} text]} {
        regexp {#(\d+)} $text - n
    }
    set start -
    if {$n ne "" && ![catch {dev::read [dev::ledger::startFile $n]} t]} { set start [string trim $t] }
    set s [dev::ledger::sessionLog $log]
    foreach k {model calls tokens} {
        if {[set $k] eq ""} { set $k [dict get $s $k] }
        if {[set $k] eq ""} { set $k - }
    }
    set line "$start $model $calls $tokens"
    if {[dev::ledger::parse $line] eq ""} { dev::fail "ledger: bad numbers: $line" }
    set tree [exec git hash-object -w -t tree --stdin << ""]
    set commit [exec git commit-tree $tree -m $line]
    exec git push -q origin -f $commit:refs/ledger/$branch 2>@1
    puts "ledger: refs/ledger/$branch: $line"
}

# The rows of `cost.tsv` of `ztcl code` (#2521) since SINCE (seconds), as
# a dict of command -> {count bytes us}.
proc dev::ledger::costs {path since} {
    set d [dict create]
    if {![file isfile $path]} { return $d }
    foreach line [split [dev::read $path] \n] {
        lassign [split $line \t] t word bytes us
        if {![string is entier -strict $t] || $t < $since} { continue }
        if {![string is entier -strict $bytes] || ![string is entier -strict $us]} { continue }
        lassign [expr {[dict exists $d $word] ? [dict get $d $word] : {0 0 0}}] c b u
        dict set d $word [list [incr c] [incr b $bytes] [incr u $us]]
    }
    return $d
}

dev::sub ledger tools {
    List the commands of `ztcl code` by cost: the count of runs, the
    bytes of output (about 4 bytes a token), and the run time, from
    the file `ztcl-code/cost.tsv` of the git folder.
} {
    -days 7 "the days to count"
} {
    set g [exec git rev-parse --git-common-dir]
    set since [expr {[clock seconds] - $days * 86400}]
    set d [dev::ledger::costs [file join $g ztcl-code cost.tsv] $since]
    if {![dict size $d]} { puts "ledger tools: no run of ztcl code in $days days"; return }
    set rows {}
    dict for {w v} $d { lassign $v c b u; lappend rows [list $w $c $b $u] }
    puts [format "%-14s %6s %10s %9s %9s" command runs bytes "bytes/run" "ms/run"]
    foreach r [lsort -integer -decreasing -index 2 $rows] {
        lassign $r w c b u
        puts [format "%-14s %6d %10d %9d %9.1f" $w $c $b [expr {$b / $c}] [expr {$u / 1000.0 / $c}]]
    }
}

dev::sub ledger reviews {
    List the reviewers by the true rate of their findings: the share of
    the marked findings that the land fixed, from the Review lines of
    the lands (#2522).
} {
    -days 30 "the days to count"
} {
    set f [dev::ledger::reviewStore]
    set since [expr {[clock seconds] - $days * 86400}]
    set d [dict create]
    if {[file exists $f]} {
        foreach l [split [dev::read $f] \n] {
            lassign [split $l \t] t repo sha name model fixed false skipped
            if {![string is entier -strict $t] || $t < $since} continue
            set k [list $name $model]
            lassign [expr {[dict exists $d $k] ? [dict get $d $k] : {0 0 0 0}}] n a b c
            dict set d $k [list [incr n] [incr a $fixed] [incr b $false] [incr c $skipped]]
        }
    }
    if {![dict size $d]} { puts "ledger reviews: no review in $days days"; return }
    puts [format "%-16s %-18s %5s %6s %6s %8s %6s" reviewer model lands fixed false skipped true%]
    dict for {k v} $d {
        lassign $k name model
        lassign $v n a b c
        set pct [expr {$a + $b ? round(100.0 * $a / ($a + $b)) : 0}]
        puts [format "%-16s %-18s %5d %6d %6d %8d %5d%%" $name $model $n $a $b $c $pct]
    }
}
