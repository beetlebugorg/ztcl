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
# stays. rd with a \\?\ path then removes the rest. The lanes of a check
# run in `wt` (WT-lane2 and on, tools/dev/check/lanes.tcl) go too: a run
# that was stopped, as by stopMainCheck, leaves them. Only a folder with
# the mark of a lane goes, so a folder of a person with such a name stays.
proc dev::land::dropTree {wt} {
    foreach lane [glob -nocomplain -types d $wt-lane\[0-9\]*] {
        if {![catch {dev::read [file join $lane .git]} text]
            && [regexp {^gitdir: (.+)$} [string trim $text] -> dir]
            && [file isfile [file join [file normalize [file join $lane $dir]] dev-lane]]} {
            dropTree $lane
        }
    }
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
            lassign [streamCached $wt $cache "${wrap}zig build"] code lines
            if {$code != 0} {
                puts "land: the build of main failed: build it again"
                lassign [stream $wt "${wrap}zig build"] code lines
            }
            # With no build of main, a check has the state "unknown", and
            # the file does not keep it.
            set got [dict create]
            if {$code == 0} {set got [states [lindex [streamCached $wt $cache "${wrap}$dev check run $todo"] 1]]}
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

# Of the checks `names`, which fail at the commit `base` of main too, the
# ones with no failure that `base` has not: only these are old. One check
# holds many cases, such as each file of a suite, so a case that failed
# at `base` excuses only itself, and a new case in the same check is a
# new break (ztcl#2402 for a branch; the check of main after the lands).
proc dev::land::sameFails {dir base wt names} {
    lmap n $names {
        set new [newFails $dir $base $wt $n]
        if {[llength $new]} {
            puts "land: $n fails at [string range $base 0 9] too, and has [llength $new] failures more: [lindex $new 0]"
            continue
        }
        set n
    }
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
# A manifest of h/ can name an output of o/ that is gone, and Zig fails on
# that hit (#2376). With no manifest, a step builds again. So h/ empties
# first: a prune that stops on the way leaves outputs that no manifest
# names, and never a manifest with no output. It empties again at the
# end, as a build that shares the cache can write a manifest meanwhile.
proc dev::land::prune {cache limit} {
    if {[catch {exec du -sm $cache/} du] || [lindex $du 0] <= $limit * 1024} return
    set total [lindex $du 0]
    puts "land: the Zig cache has $total MB: prune it"
    emptyManifests $cache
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
    dropOld $h
    if {![file isdirectory $h]} return
    set old $h.old-[pid]
    file rename $h $old
    file mkdir $h
    file delete -force $old
}

# Deletes PATH.old-PID, which a rename of PATH left behind when its process
# stopped before the delete: du of the cache never counts it, and nobody
# else deletes it. The folder of a process that still runs stays.
proc dev::land::dropOld {path} {
    foreach old [glob -nocomplain -directory [file dirname $path] -- "[file tail $path].old-*"] {
        if {[regexp {\.old-(\d+)$} $old - pid] && ($pid == [pid] || ![alive $pid])} {
            catch {file delete -force $old}
        }
    }
}

# Gives the line of the output `text` that says that the Zig cache names
# an output that is gone, or "": an output of o/ went, and its manifest in
# h/ stayed (#2376). A file that the code imports and that is missing
# gives the first form too: then the step runs twice, and fails twice.
proc dev::land::cacheFault {text} {
    foreach re {
        {unable to load [^\n]*: FileNotFound[^\n]*}
        {FileNotFound[^\n]*[/\\]o[/\\][0-9a-f]{32}[^\n]*}
        {checking cache failed[^\n]*}
    } {
        if {[regexp $re $text line]} {return $line}
    }
    return ""
}

# Runs `command` in `dir` as stream does. When it fails on a manifest of
# the Zig cache `cache` whose output is gone, it empties the manifests
# and runs the command once more: the fault stays until the manifest
# goes, whatever took the output. A host that sets ZIG_LOCAL_CACHE_DIR
# gives Zig that cache in place of `cache` (linkCache).
proc dev::land::streamCached {dir cache command} {
    lassign [stream $dir $command] code lines
    if {$code != 0 && [set fault [cacheFault [join $lines \n]]] ne ""} {
        puts "land: [string range $fault 0 119]: empty the manifests of the Zig cache, and run it again"
        flush stdout
        if {[info exists ::env(ZIG_LOCAL_CACHE_DIR)] && $::env(ZIG_LOCAL_CACHE_DIR) ne ""} {set cache $::env(ZIG_LOCAL_CACHE_DIR)}
        emptyManifests $cache
        lassign [stream $dir $command] code lines
    }
    list $code $lines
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
        if {$close && $closes} {
            # The milestone of a release shows what the release has.
            # An issue of a release that is out stays there.
            set m [milestone]
            if {![catch {exec gh issue view $n --json milestone -q .milestone.title 2>@1} has] && [regexp {^v\d} $has] && $has ne $m} {set m ""}
            if {$m ne "" && [catch {exec gh issue edit $n --milestone $m 2>@1} err]} {puts "land: #$n does not go into $m: $err"}
            catch {exec gh issue close $n}
        }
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
        # Only the name of the check goes on: the author makes the commit.
        exec git -C $wt checkout -q -- .
        puts "land: a tool repairs $n: $message"
        lappend done $n
    }
    return $done
}
