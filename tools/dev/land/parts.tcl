# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The parts of ./dev land (tools/dev/land.tcl): the shared Zig cache, the
# states of a run, the run of the failed checks on main, the issues of
# the commits, and the text of a comment.

# Links the Zig cache of the merges into a worktree: a link where the
# host allows one, else the variable of Zig and a folder of its own for
# the tools that write there. With ZIG_LOCAL_CACHE_DIR set, no link.
proc dev::land::linkCache {wt cache} {
    # A host that gives Zig its own cache folder (ZIG_LOCAL_CACHE_DIR)
    # needs no link: the tools that write to .zig-cache get a real folder.
    if {[info exists ::env(ZIG_LOCAL_CACHE_DIR)] && $::env(ZIG_LOCAL_CACHE_DIR) ne ""} {
        file mkdir [file join $wt .zig-cache]
        return
    }
    if {[catch {file link -symbolic [file join $wt .zig-cache] $cache}]} {
        set ::env(ZIG_LOCAL_CACHE_DIR) $cache
        file mkdir [file join $wt .zig-cache]
    }
}

# Removes the worktree `wt`. On Windows, `file delete` drops a dot at
# the end of a name, as Tcl does, so a file such as `._.` of zig-pkg
# stays. rd with a \\?\ path then removes the rest.
proc dev::land::dropTree {wt} {
    if {![file exists $wt]} return
    catch {dev::git worktree remove --force $wt}
    catch {file delete -force $wt}
    if {[file exists $wt] && $::tcl_platform(platform) eq "windows"} {
        exec cmd /c rd /s /q "\\\\?\\[file nativename [file normalize $wt]]"
    }
    catch {dev::git worktree prune}
}

# The state of each check in the lines of a run: name -> ok, fail, or
# skip. A timeout is a fail.
proc dev::land::states {lines} {
    set out [dict create]
    foreach line $lines {
        if {[regexp {^(ok|FAIL|skip|timeout)\s+(\S+)} $line - state name]} {
            dict set out $name [dict get {ok ok FAIL fail skip skip timeout fail} $state]
        }
    }
    return $out
}

# The state of the checks `names` on main at the commit `base`, as a
# dict: name -> ok, fail, or skip. The file GITDIR/dev-land/main-BASE.tsv
# keeps the states, so each check runs at most once for each commit of
# main. The run is in the worktree GITDIR/dev-merge/wt-main.
proc dev::land::onMain {dir base names cache wrap dev} {
    set f [file join $dir main-$base.tsv]
    foreach old [glob -nocomplain -directory $dir main-*.tsv main-*.fail] {
        if {![string match main-$base.* [file tail $old]]} {file delete $old}
    }
    set known [dict create]
    if {[file exists $f]} {
        foreach line [split [dev::read $f] \n] {
            if {[llength $line] == 2} {dict set known {*}$line}
        }
    }
    set todo [lmap n $names {if {[dict exists $known $n]} continue; set n}]
    if {[llength $todo]} {
        puts "land: run [join $todo {, }] on main [string range $base 0 9]"
        set wt [file join [workRoot] ztcl-land-main-[pid]]
        try {
            dropTree $wt
            dev::git worktree add -q --detach $wt $base
            linkCache $wt $cache
            # A failed build of main runs one more time: a build can die
            # of the memory cap of a slot.
            lassign [stream $wt "${wrap}zig build"] code lines
            if {$code != 0} {
                puts "land: the build of main failed: build it again"
                lassign [stream $wt "${wrap}zig build"] code lines
            }
            # With no build of main, a check has the state "unknown", and
            # the file does not keep it.
            set got [dict create]
            if {$code == 0} {set got [states [lindex [stream $wt "${wrap}$dev check run $todo"] 1]]}
            foreach n $todo {
                set st [expr {[dict exists $got $n] ? [dict get $got $n] : "unknown"}]
                dict set known $n $st
                if {$st eq "fail"} {
                    dev::write [file join $dir main-$base.$n.fail] [join [failLines $wt $n] \n]\n
                }
                if {$st ne "unknown"} {dev::write $f "$n $st\n" a}
            }
        } finally {
            dropTree $wt
        }
    }
    dict filter $known script {n -} {expr {$n in $names}}
}

# The failure lines of the check `name` in its newest log of the
# worktree `wt`: each line that starts with FAIL, and each case of the
# check that failed, or each line of the log when it has neither, with
# each hash of 16 hex digits or more as H. The
# path of the worktree reads WT, so a line of the branch equals the line
# of main (ztcl#2402).
proc dev::land::failLines {wt name} {
    set log ""
    foreach run [lsort -decreasing [glob -nocomplain -types d -directory [file join $wt .dev runs] *]] {
        if {[file exists [file join $run $name.log]]} {set log [file join $run $name.log]; break}
    }
    if {$log eq ""} {return {}}
    set out {}
    foreach line [split [dev::read $log] \n] {
        set fail [string match FAIL* $line]
        if {!$fail && [string match "##dev case *" $line]} {
            catch {set fail [expr {[lindex $line 3] eq "fail"}]}
        }
        if {$fail} {lappend out [string map [list $wt WT] $line]}
    }
    # A check that prints no FAIL line, such as file-size, gives each line
    # of its log that names an error or a failure: else main keeps no
    # lines for it, and a branch that makes the failure worse lands while
    # main fails the check too. Other lines, such as the summary of a
    # test run, change from run to run and are no failure.
    if {![llength $out]} {
        foreach line [split [dev::read $log] \n] {
            set line [string trim $line]
            if {![regexp -nocase {error|fail|panic|abort|more than} $line]} continue
            if {[regexp {^\+- run } $line]} continue
            lappend out [string map [list $wt WT] $line]
        }
    }
    lsort -unique [lmap line $out {steady $line}]
}

# LINE with the parts that change from run to run made fixed: a hash of a
# cache path, a time, a size of memory, and a folder named by numbers,
# such as the folder of a process. A count of lines stays, so a file more
# over its limit is a new line.
proc dev::land::steady {line} {
    regsub -all {[0-9a-f]{16,}} $line H line
    regsub -all {\m[0-9]+(\.[0-9]+)?(ns|us|ms|s|m)\M} $line T line
    regsub -all {MaxRSS:\S+} $line MaxRSS:M line
    regsub -all {/[0-9]+(-[0-9]+)*(?=/)} $line /N line
    regsub -all {(-[a-z]+)-[0-9]+(?=/|$|\s)} $line {\1-N} line
    return $line
}

# The failure lines of the check `name` that main has not, at the commit
# `base`: an empty list when main has each one, or when onMain kept no
# lines for the check.
proc dev::land::newFails {dir base wt name} {
    set f [file join $dir main-$base.$name.fail]
    if {![file exists $f]} {return {}}
    set main [split [string trimright [dev::read $f] \n] \n]
    lmap l [failLines $wt $name] {if {$l in $main} continue; set l}
}

# The table of the checks of a run, with each check, its state, and its
# time, and the checks that fail on main too.
proc dev::land::table {lines onMain} {
    set rows {}
    set notes {}
    foreach line $lines {
        if {[regexp {^(ok|FAIL|skip|timeout)\s+(\S+)\s+(.*)$} $line - state name rest]} {
            set time [expr {[regexp {^(\d+) s} $rest - s] ? "$s s" : ""}]
            set why [string trim [regsub {^\d+ s\s*} $rest ""]]
            set state [string tolower $state]
            if {$name in $onMain} {set state "fail, on main too"}
            lappend rows "| $name | $state | $time | [string map {| /} $why] |"
        } elseif {[regexp {^(later:|check:)} $line]} {
            lappend notes $line
        }
    }
    set text "| Check | State | Time | Note |\n|---|---|---|---|\n[join $rows \n]\n"
    if {[llength $notes]} {append text "\n[join $notes \n]\n"}
    if {[llength $onMain]} {
        append text "\nThese checks fail on main too, so they do not stop the land: [join $onMain {, }].\n"
    }
    return $text
}

# The folder of the worktrees of the lander and of ./dev start:
# $DEV_WORKTREES, else /data/fx when the host has it (a second disk),
# else the folder of the main checkout.
proc dev::land::workRoot {} {
    if {[info exists ::env(DEV_WORKTREES)] && $::env(DEV_WORKTREES) ne ""} {return $::env(DEV_WORKTREES)}
    if {[file isdirectory /data/fx]} {return /data/fx}
    file dirname [file dirname [gitdir]]
}

# The shared Zig cache of the repo: $ZTCL_ZIG_CACHE, else
# ~/Projects/.cache/ztcl-zig. Each worktree of the lander links its
# .zig-cache there. Agents never delete it; the lander prunes it.
proc dev::land::cacheDir {} {
    if {[info exists ::env(ZTCL_ZIG_CACHE)] && $::env(ZTCL_ZIG_CACHE) ne ""} {return $::env(ZTCL_ZIG_CACHE)}
    file join $::env(HOME) Projects .cache ztcl-zig
}

# Prunes the cache when it has more than `limit` GB: it deletes the
# oldest outputs (the folders of o/) until the cache has 2/3 of the limit.
# Then it empties h/. A manifest of h/ can name an output of o/ that is
# gone, and Zig fails on that hit (#2376). With no manifest, a step
# builds again.
proc dev::land::prune {cache limit} {
    if {[catch {exec du -sm $cache/} du] || [lindex $du 0] <= $limit * 1024} return
    set total [lindex $du 0]
    puts "land: the Zig cache has $total MB: prune it"
    set dirs [lsort -index 0 -integer [lmap d [glob -nocomplain -directory [file join $cache o] *] {
        list [file mtime $d] $d
    }]]
    foreach entry $dirs {
        if {$total <= $limit * 1024 * 2 / 3} break
        set d [lindex $entry 1]
        if {![catch {exec du -sm $d} m]} {incr total -[lindex $m 0]}
        file delete -force $d
    }
    emptyManifests $cache
}

# Empties the folder h/ of a Zig cache. A build that runs now still
# finds the folder.
proc dev::land::emptyManifests {cache} {
    set h [file join $cache h]
    if {![file isdirectory $h]} return
    set old $h.old-[pid]
    file rename $h $old
    file mkdir $h
    file delete -force $old
}

# The issues that the commits base..head name: a dict, number -> 1 when
# a commit closes it (Closes, Fixes, Resolves #N), else 0.
proc dev::land::issues {wt base head} {
    set out [dict create]
    set text [exec git -C $wt log --format=%B $base..$head]
    # Only the forms "Closes #N", "Fixes #N", "Resolves #N", "Refs #N",
    # and "Part of #N" name an issue of the work. A bare "#15" can be the
    # number of a test or of a TIP. The number can have the name of the
    # repo of the work in front, as "ztk#N" or "beetlebugorg/ztk#N"; an
    # issue of another repo is not one of the work.
    set repo [dev::land::repoName $wt]
    set pre [expr {$repo eq "" ? "" : "(?:(?:\[\\w.-\]+/)?[regsub -all {\W} $repo {\\&}])?"}]
    foreach {- verb n} [regexp -all -inline -nocase "\\m(close\[sd\]?|fix(?:e\[sd\])?|resolve\[sd\]?|refs?|part of)\\s+$pre#(\\d+)\\M" $text] {
        set closes [regexp -nocase {^(close|fix|resolve)} $verb]
        if {![dict exists $out $n] || $closes} {dict set out $n $closes}
    }
    return $out
}

# The name of the repo of the worktree WT, from the URL of origin: "ztk"
# for git@github.com:beetlebugorg/ztk.git. "" with no origin.
proc dev::land::repoName {wt} {
    if {[catch {exec git -C $wt remote get-url origin} url]} {return ""}
    return [file rootname [file tail [string trimright $url /]]]
}

# The text of stage N (1 the base, 2 main, 3 the branch) of a file with a
# conflict, or "" when the stage does not exist.
proc dev::land::stage {wt n f} {
    if {[catch {exec git -C $wt show :$n:$f} text]} {return ""}
    return $text
}

# The merge of the record of the suites (docs/dev/suite-counts*.tsv): the
# larger count of each file, and a total of main plus the change of the
# branch.
proc dev::land::mergeCounts {base ours theirs} {
    set rows [dict create]
    set head ""
    foreach {which text} [list base $base ours $ours theirs $theirs] {
        foreach line [split $text \n] {
            if {[string match #* $line]} {set head $line; continue}
            set cols [split $line \t]
            if {[llength $cols] < 2} continue
            dict set rows [lindex $cols 0] $which [lrange $cols 1 end]
        }
    }
    set out [list $head]
    set total {}
    foreach name [lsort [dict keys $rows]] {
        set r [dict get $rows $name]
        set o [expr {[dict exists $r ours] ? [dict get $r ours] : {}}]
        set t [expr {[dict exists $r theirs] ? [dict get $r theirs] : {}}]
        set b [expr {[dict exists $r base] ? [dict get $r base] : {}}]
        set cols {}
        for {set i 0} {$i < max([llength $o], [llength $t])} {incr i} {
            set x [lindex $o $i]; set y [lindex $t $i]; set z [lindex $b $i]
            foreach v {x y z} {if {![string is integer -strict [set $v]]} {set $v 0}}
            lappend cols [expr {$name eq "total" ? $x + $y - $z : max($x, $y)}]
        }
        if {$name eq "total"} {set total $cols; continue}
        lappend out [join [concat [list $name] $cols] \t]
    }
    if {[llength $total]} {lappend out [join [concat total $total] \t]}
    join $out \n
}

# Resolves the conflicts of a rebase that the lander knows: tests that
# both sides appended to a test file (it keeps both), and the record of
# the suites. Gives the files with a conflict that it cannot resolve.
proc dev::land::autoResolve {wt} {
    set left {}
    foreach f [split [exec git -C $wt diff --name-only --diff-filter=U] \n] {
        if {$f eq ""} continue
        if {[regexp {^docs/dev/suite-counts[^/]*\.tsv$} $f]} {
            set text [mergeCounts [stage $wt 1 $f] [stage $wt 2 $f] [stage $wt 3 $f]]
        } elseif {[regexp {^(src/tests\.zig|src/.*tests?\.zig|tests/.*)$} $f]} {
            set tmp [file join [gitdir] dev-land merge]
            file mkdir $tmp
            foreach n {1 2 3} {dev::write [file join $tmp $n] "[stage $wt $n $f]\n"}
            if {[catch {exec git merge-file -p --union [file join $tmp 2] [file join $tmp 1] [file join $tmp 3]} text]} {
                lappend left $f
                continue
            }
        } else {
            lappend left $f
            continue
        }
        dev::write [file join $wt $f] "$text\n"
        exec git -C $wt add -- $f
        puts "land: resolved the conflict in $f"
    }
    return $left
}

# Continues a rebase after its conflicts with autoResolve. Gives "" when
# the rebase ends, else the files with a conflict that stay.
proc dev::land::finishRebase {wt} {
    for {set k 0} {$k < 100} {incr k} {
        if {![file exists [exec git -C $wt rev-parse --git-path rebase-merge]]
                && ![file exists [exec git -C $wt rev-parse --git-path rebase-apply]]} {return ""}
        set left [autoResolve $wt]
        if {[llength $left]} {return $left}
        if {[catch {exec git -C $wt diff --cached --quiet}]} {
            # The next stop of the rebase is a new conflict: the loop
            # resolves it.
            catch {exec -ignorestderr env GIT_EDITOR=true git -C $wt -c rerere.enabled=false rebase --continue}
        } else {
            # A commit with no change after the merge: main has it.
            catch {exec -ignorestderr git -C $wt -c rerere.enabled=false rebase --skip}
        }
    }
    return [list "(too many steps)"]
}

# The open milestone that ships next: of the open milestones with a
# version name (v1.0.0-beta.19), the one with the nearest due date, else
# the oldest one.
proc dev::land::milestone {} {
    set jq {[.[] | select(.title | test("^v[0-9]"))] | sort_by(.due_on // "9999", .number) | .[0].title // ""}
    if {[catch {exec gh api "repos/{owner}/{repo}/milestones?state=open&per_page=100" --jq $jq} m]} {return ""}
    return $m
}

# Posts `text` on each issue of `issues`, and closes the issues that a
# commit closes when `close` is 1.
proc dev::land::tell {dir issues text close} {
    if {$::dev::land::quiet} return
    set f [file join $dir comment.md]
    dev::write $f $text
    dict for {n closes} $issues {
        if {[catch {exec gh issue comment $n --body-file $f} err]} {puts "land: no comment on #$n: $err"}
        if {$close && $closes} {catch {exec gh issue close $n}}
    }
    file delete $f
}

# The checks that a land fixes itself: a failure of format is no reason
# to stop a land. Generated files are not in git (ztcl#2365), so no
# fixer writes one. Each fixer is a commit message and a shell command
# in the worktree; $Z is the ztcl program of the worktree, and $FILES
# the files that the land changes.
variable dev::land::fixers {
    fmt           {"Format with zig fmt"
                   {printf '%s\n' $FILES | grep -E '[.](zig|zon)$' | while read -r f; do [ -f "$f" ] && zig fmt "$f"; done; true}}
    copyright     {"Add the copyright line to the new files"
                   {$Z --allow file,channels,exec --tclsh tools/dev/land/copyright-fix.tcl $FILES}}
}

# Fixes the failed checks of `failed` that have a fixer, with one commit
# for each. Gives the names of the fixed checks.
proc dev::land::autoFix {wt base failed} {
    variable fixers
    set files [split [exec git -C $wt diff --name-only $base HEAD] \n]
    set done {}
    foreach n $failed {
        if {![dict exists $fixers $n]} continue
        lassign [dict get $fixers $n] message command
        set env [list Z=[file join $wt zig-out bin ztcl] FILES=[join $files " "]]
        if {[catch {exec env {*}$env sh -c "cd '$wt' && $command" 2>@1} out]} {
            puts "land: the fixer of $n failed: [lindex [split $out \n] end]"
            continue
        }
        if {[exec git -C $wt status --porcelain --untracked-files=no] eq ""} continue
        exec git -C $wt -c user.name=Jeremy\ Collins -c user.email=jeremy.collins@beetlebug.org commit -qam $message
        puts "land: fixed $n: $message"
        lappend done $n
    }
    return $done
}
