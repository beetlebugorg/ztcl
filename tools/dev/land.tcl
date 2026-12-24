# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev land REF: the only way to main (AGENTS.md). It checks a branch on
# the newest main, and pushes it to main only when each check passes.
# There are no pull requests.
#
#   ./dev land fix-zlib        land a local branch or commit
#   ./dev land land/fix-zlib   land a pushed branch land/NAME
#   ./dev land -watch          land each pushed branch land/NAME, in order
#   ./dev land fix-zlib -dry   check only: no push, no comment
#
# A branch land/NAME has a fast path. The session that pushes it runs the
# unit tests and the suites first. When its base is main, or when no file
# that it changes changed on main since its base, it lands after a
# compile check only (zig build).
#
# The steps for the other refs:
#
# 1. Take the lock of the repo: the file GITDIR/dev-land/lock, where
#    GITDIR is the common git folder of each worktree. A second land on
#    the same machine waits. A lock of a process that is gone is stale.
# 2. Fetch main, and merge the refs into origin/main, one after the other,
#    as one stack, in the temp worktree ztcl-land of $DEV_WORKTREES, else
#    of /data/fx when the host has it, else beside the main checkout. A
#    ref with a conflict or a merge commit leaves the stack.
# 3. Build the `ztcl` program, then run
#    `./dev check run -changed origin/main -land`: the checks of the
#    areas of the changed files, `unit` always, and `wasm-build` for a
#    change of src/ (tools/dev/check.tcl). The .zig-cache of the worktree
#    is a link to the shared cache of the repo, ~/Projects/.cache/ztcl-zig
#    ($ZTCL_ZIG_CACHE). The lander prunes it when it has more than 30 GB.
# 4. A check that fails runs on main too, at the same commit. When each
#    failed check fails on main too, the land goes on, and the comment
#    names those checks. GITDIR/dev-land/main-SHA.tsv keeps the states of
#    main, so a check runs at most once for each commit of main.
# 5. When the stack fails, split it in two halves and land each half (a
#    bisection). Only the refs with a failure stay.
# 6. Fetch main again. When main moved during the checks, go back to
#    step 2 (at most -tries times). Then push the stack to main with a
#    fast-forward. A push that main refuses is a move of main too.
# 7. For each #N in the messages of the commits, comment on issue N:
#    "Landed in SHA, ships in MILESTONE", with the checks and their times.
#    "Closes #N" (or Fixes, Resolves) closes the issue. Delete the branch
#    land/NAME.
#
# A failed land comments on each issue with the failed checks, keeps the
# branch, and records the commit in GITDIR/dev-land/failed, so -watch
# does not land the same commit again. A new push to the branch is a new
# commit, and -watch lands it.
#
# -watch also checks main in the background after the lands (-main): a
# red main writes GITDIR/dev-land/red, and -watch lands nothing until a
# fix lands by hand with ./dev land REF and main passes again.

dev::command land "Land a branch on main: merge, check, and push. The only way to main."

namespace eval dev::land {
    variable quiet 0
    # The dev tool on Windows, as a command line for open |. cmd finds
    # dev.cmd by the path .\dev.cmd: with NoDefaultCurrentDirectoryInExePath
    # set, cmd does not look in the current folder for a bare name.
    variable devCmd {cmd /c .\\dev.cmd}
}

# The common git folder of the tree, as an absolute path.
proc dev::land::gitdir {} {
    file normalize [dev::path [dev::git rev-parse --git-common-dir]]
}

# 1 when the process `pid` of this host runs.
proc dev::land::alive {pid} {
    if {![string is integer -strict $pid]} {return 0}
    if {$::tcl_platform(platform) eq "windows"} {
        return [expr {![catch {exec tasklist /FI "PID eq $pid" /NH} out] && [string match "*$pid*" $out]}]
    }
    # A zombie (state Z) is a process that ended.
    if {![catch {dev::read /proc/$pid/stat} st] && [lindex [regexp -inline {\) (\S)} $st] 1] eq "Z"} {return 0}
    expr {![catch {exec kill -0 $pid}]}
}

# Takes the lock of the repo, and waits while another land holds it.
# The lock is a file that only one process can make (EXCL).
proc dev::land::lock {dir what} {
    file mkdir $dir
    set lock [file join $dir lock]
    set said 0
    while {[catch {open $lock {WRONLY CREAT EXCL}} ch]} {
        set who ""
        catch {set who [string trim [dev::read $lock]]}
        lassign $who pid host
        if {$host eq [info hostname] && ![alive $pid]} {
            puts "land: the lock of process $pid is stale: take it"
            file delete -force $lock
            continue
        }
        if {!$said} {puts "land: wait for the land that holds the lock: $who"; set said 1}
        after 15000
    }
    puts $ch "[pid] [info hostname] $what [clock format [clock seconds] -format %H:%M:%S]"
    close $ch
    return $lock
}

# Runs a command in the folder `dir`, prints each line of its output,
# and gives {exit-code lines}.
proc dev::land::stream {dir command} {
    set here [pwd]
    cd $dir
    set ch [open "|$command 2>@1" r]
    cd $here
    # A check can print bytes that are not valid in the system encoding.
    # A strict read stops the lander with an error, so the read puts a
    # replacement character in place of each bad byte. A Tcl with no
    # encoding profiles has no -profile option and reads the bytes as
    # before.
    catch {chan configure $ch -profile replace}
    set lines {}
    while {[gets $ch line] >= 0} {
        puts $line
        flush stdout
        lappend lines $line
    }
    set code 0
    if {[catch {close $ch} msg opts]} {
        set ec [dict get $opts -errorcode]
        set code [expr {[lindex $ec 0] eq "CHILDSTATUS" ? [lindex $ec 2] : 1}]
    }
    list $code $lines
}

# Gives the item of a ref: a dict with the ref, the branch land/NAME (or
# no branch), and the commit.
proc dev::land::resolve {ref} {
    set branch ""
    if {[string match land/* $ref]} {
        set branch $ref
        if {[catch {dev::git fetch -q origin +refs/heads/$ref:refs/remotes/origin/$ref} err]} {
            error "no branch $ref on origin: $err"
        }
        set commit [dev::git rev-parse refs/remotes/origin/$ref]
    } elseif {[catch {dev::git rev-parse --verify -q $ref^{commit}} commit]} {
        error "no branch or commit $ref"
    }
    dict create ref $ref branch $branch commit $commit
}

# 1 when a branch land/NAME can land after a compile check only. The
# session that pushes land/NAME runs the unit tests and the suites
# first. So the branch needs no tests when its base is main, or when no
# file that it changes changed on main since its base.
proc dev::land::fast {item main} {
    if {[dict get $item branch] eq ""} {return 0}
    set commit [dict get $item commit]
    set base [dev::git merge-base $commit $main]
    if {$base eq $main} {return 1}
    set mine [split [dev::git diff --name-only $base $commit] \n]
    foreach f [split [dev::git diff --name-only $base $main] \n] {
        if {$f ne "" && $f in $mine} {return 0}
    }
    return 1
}

# Makes the worktree `wt` at origin/main, and merges each item into it, one
# after the other: a stack. No commit of a branch changes, so each keeps the
# signature of its author (sign.tcl). Gives the commit of main. A conflict
# gives the error code {LAND index message}.
proc dev::land::prepare {wt items} {
    dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    set main [dev::git rev-parse origin/main]
    dropTree $wt
    dev::git worktree add -q --detach $wt $main
    set i 0
    foreach item $items {
        set commit [dict get $item commit]
        if {[dev::git rev-list $main..$commit] eq ""} {
            return -code error -errorcode [list LAND $i "the branch has no commit that main does not have"] empty
        }
        set left [dev::sign::merge $wt [dict get $item ref] $commit]
        if {$left eq "?"} {error "git cannot merge [dict get $item ref]"}
        if {[llength $left]} {
            return -code error -errorcode [list LAND $i "the branch does not merge into main: a conflict in [join $left {, }]. Merge origin/main into it by hand, sign that merge, and push it again"] conflict
        }
        incr i
    }
    return $main
}

source [file join [file dirname [info script]] land parts.tcl]

# The names of the items, for a line of output.
proc dev::land::names {items} {
    join [lmap item $items {format "%s (%s)" [dict get $item ref] [string range [dict get $item commit] 0 9]}] {, }
}

# Appends one line to the record of the lander builds,
# /data/fx/lander-events.log ($DEV_LAND_EVENTS), when its folder exists:
#   HH:MM START repo run-id path branches issues
#   HH:MM END repo run-id LANDED sha|FAILED check minutes
proc dev::land::event {text} {
    if {$::dev::land::quiet} return
    set f [expr {[info exists ::env(DEV_LAND_EVENTS)] ? $::env(DEV_LAND_EVENTS) : "/data/fx/lander-events.log"}]
    if {![file isdirectory [file dirname $f]]} return
    if {[catch {
        set ch [open $f a]
        puts $ch "[clock format [clock seconds] -format %H:%M] $text"
        close $ch
    } err]} {puts "land: no event line: $err"}
}

# Merges the stack `items` into main, checks it, and pushes it to main.
# Mode "build" builds only; mode "full" runs the checks of a land. Gives
# a dict: result (landed, failed, moved, wait, dry, or conflict), base, sha,
# lines, onMain, and for a conflict the index and the message.
proc dev::land::attempt {items o mode} {
    dict with o {}
    set dir [file join [gitdir] dev-land]
    set wt [file join [workRoot] ztcl-land]
    set cache [cacheDir]
    set wrap [expr {$wrap eq "" ? "" : "$wrap "}]
    set dev [expr {$::tcl_platform(platform) eq "windows" ? $::dev::land::devCmd : "./dev"}]
    set out [dict create result moved lines {} onMain {}]
    set id [clock format [clock seconds] -format %H%M%S]-[pid]
    set path [expr {$mode eq "build" ? "fast" : [llength $items] > 1 ? "stack" : "full"}]
    set nums {}
    dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    foreach item $items {
        catch {lappend nums {*}[lmap n [dict keys [issuesOf $item [dev::git rev-parse origin/main]]] {set n "#$n"}]}
    }
    event "START ztcl $id $path [join [lmap item $items {dict get $item ref}] ,] [expr {[llength $nums] ? [join [lsort -unique $nums] ,] : "-"}]"
    # A branch with a review and no marks of its findings (#2522).
    foreach item $items {
        catch {
            set w [dev::ledger::reviewWarning [dev::git log --format=%B origin/main..[dict get $item ref]]]
            if {$w ne ""} { puts "land: warning: $w" }
        }
    }
    set t0 [clock seconds]
    try {
        set out [attemptRuns $items $o $mode $dir $wt $cache $dev $out]
    } on error {msg opts} {
        event "END ztcl $id FAILED error [expr {([clock seconds] - $t0) / 60}]"
        return -options $opts $msg
    }
    set mins [expr {([clock seconds] - $t0) / 60}]
    switch [dict get $out result] {
        landed {event "END ztcl $id LANDED [string range [dict get $out sha] 0 9] $mins"}
        dry {event "END ztcl $id DRY passed $mins"}
        conflict {event "END ztcl $id FAILED merge $mins"}
        wait {event "END ztcl $id FAILED no-answer $mins"}
        moved {event "END ztcl $id FAILED main-moved $mins"}
        default {
            set bad [lmap {n st} [states [dict get $out lines]] {if {$st ne "fail" || $n in [dict get $out onMain]} continue; set n}]
            event "END ztcl $id FAILED [expr {[llength $bad] ? [join $bad ,] : "checks"}] $mins"
        }
    }
    return $out
}

proc dev::land::attemptRuns {items o mode dir wt cache dev out} {
    dict with o {}
    set wrap [expr {$wrap eq "" ? "" : "$wrap "}]
    for {set try 1} {$try <= $tries} {incr try} {
        if {[catch {prepare $wt $items} base opts]} {
            set ec [dict get $opts -errorcode]
            if {[lindex $ec 0] ne "LAND"} {return -options $opts $base}
            return [dict create result conflict index [lindex $ec 1] message [lindex $ec 2] base "" sha "" lines {} onMain {}]
        }
        linkCache $wt $cache
        dict set out base $base
        puts "land: [names $items] on main [string range $base 0 9], run $try ($mode)"
        set t0 [clock seconds]
        lassign [stream $wt "${wrap}zig build"] code lines
        buildTime $wt [expr {[clock seconds] - $t0}]
        if {$code == 0 && $mode eq "full"} {
            set opts [list -changed origin/main -land]
            if {$slow} {lappend opts -slow}
            lassign [stream $wt "${wrap}$dev check run $opts"] code lines
        } elseif {$code == 0} {
            set lines [list "ok    build            the compile check of the fast path"]
        } else {
            set lines [list "FAIL  build            zig build failed"]
        }
        # A failed check with a fixer (format, generated files): the lander
        # tries the fix only to name it. It has no key, so the author makes the
        # commit. A stack goes in halves until one branch is left.
        if {$code != 0 && $mode eq "full" && [llength $items] == 1} {
            set fixed [autoFix $wt $base [dict keys [dict filter [states $lines] value fail]]]
            if {[llength $fixed]} {
                if {!$keep} {dropTree $wt}
                return [dict replace $out result conflict index 0 lines $lines message "[join $fixed {, }] fails, and a tool repairs it: run it, commit and sign, and push again"]
            }
        }
        set onMain {}
        # A failed build fails the land: main has no say on it.
        if {$code != 0 && $mode eq "full" && [dict get [dict merge {build ok} [states $lines]] build] ne "fail"} {
            set failed [dict keys [dict filter [states $lines] value fail]]
            set real [lmap n $failed {if {![dict exists $::dev::check::checks $n]} continue; set n}]
            set st [onMain $dir $base $real $cache $wrap $dev]
            set onMain [dict keys [dict filter $st value fail]]
            # A check that fails on main too stops the land when the
            # branch adds a failure to it (ztcl#2402).
            foreach n $onMain {
                set new [newFails $dir $base $wt $n]
                if {![llength $new]} continue
                set onMain [lsearch -all -inline -exact -not $onMain $n]
                puts "land: $n fails on main too, and the branch adds [llength $new] failures: [lindex $new 0]"
            }
            # A check with no result on main does not stop the land when
            # the branch changes no tool that the check names. The check
            # of main after the land finds a real break.
            set changed [split [exec git -C $wt diff --name-only $base HEAD] \n]
            foreach n [dict keys [dict filter $st value unknown]] {
                set tools [regexp -all -inline {tools/[\w./-]+} [dict get $::dev::check::checks $n command]]
                if {[llength [lmap t $tools {if {$t ni $changed} continue; set t}]]} continue
                lappend onMain $n
                puts "land: $n has no result on main: it does not stop the land"
            }
            # A run that failed with no failed check (a bad option, a
            # crash) fails the land.
            if {[llength $failed] && [llength $onMain] == [llength $failed]} {set code 0}
        }
        dict set out lines $lines
        dict set out onMain $onMain
        dict set out sha [exec git -C $wt rev-parse HEAD]
        if {$code != 0} {dict set out result failed; break}
        if {$dry} {dict set out result dry; break}
        # The signatures, and the merges of GitHub. Its silence is no "no": the
        # branch waits, and no refusal is written.
        dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
        try {
            set i 0
            set list {}
            foreach item $items {
                set odd [dev::sign::unsigned $wt $base [dict get $item commit]]
                if {[llength $odd]} {
                    if {!$keep} {dropTree $wt}
                    return [dict replace $out result conflict index $i message [dev::sign::words $odd]]
                }
                lappend list [list [dict get $item ref] [dict get $item commit]]
                incr i
            }
            set merge ""
            if {[dev::git rev-parse origin/main] eq $base} {set merge [dev::sign::merged $wt $list $base]}
        } trap {LAND ASK} text {
            puts "land: $text: [names $items] waits"
            dict set out result wait
            break
        } trap {LAND MERGE} text {
            if {!$keep} {dropTree $wt}
            return [dict replace $out result conflict index 0 message $text]
        }
        # A fast-forward of main: a push that main refuses means that main
        # moved, so the stack merges and the checks run again.
        if {$merge ne "" && ![catch {exec git -C $wt push -q origin $merge:refs/heads/main 2>@1}]} {
            dict set out sha $merge
            dict set out result landed
            break
        }
        dict set out result moved
        puts "land: main moved during the checks: merge and check again"
    }
    if {[dict get $out result] eq "failed"} {
        set logs [file join $dir logs]
        file delete -force $logs
        catch {file copy [file join $wt .dev runs] $logs}
    }
    if {!$keep} {dropTree $wt}
    return $out
}

# A build of more than 5 min is a miss of the cache: the lander says
# which cache the build used, and its size.
proc dev::land::buildTime {wt secs} {
    if {$secs <= 300} return
    set cache [file join $wt .zig-cache]
    set to [expr {[file type $cache] eq "link" ? [file readlink $cache] : $cache}]
    set size ?
    catch {set size [lindex [exec du -sm $cache/] 0]}
    set env [expr {[info exists ::env(ZIG_LOCAL_CACHE_DIR)] ? $::env(ZIG_LOCAL_CACHE_DIR) : "(not set here; the slot sets it)"}]
    puts "land: the build took $secs s: a miss of the cache? .zig-cache -> $to ($size MB), ZIG_LOCAL_CACHE_DIR $env"
}

# The issues of the commits of an item, from the original commits.
proc dev::land::issuesOf {item main} {
    set commit [dict get $item commit]
    issues [gitdir] [dev::git merge-base $commit $main] $commit
}

# Comments on the issues of each item of a stack that landed, and
# deletes its branch land/NAME.
proc dev::land::landed {items res mode secs} {
    set dir [file join [gitdir] dev-land]
    set sha [string range [dict get $res sha] 0 9]
    set m [milestone]
    set what [expr {$mode eq "build" ? "the compile check of the fast path" : "the checks of `./dev land`"}]
    foreach item $items {
        set text "Landed in $sha[expr {$m eq "" ? "" : ", ships in $m"}]."
        if {[llength $items] > 1} {append text " It landed in a stack of [llength $items] branches: [names $items]."}
        append text "\n\n<details><summary>$what ([expr {$secs / 60}] min)</summary>\n\n[table [dict get $res lines] [dict get $res onMain]]\n</details>\n"
        tell $dir [issuesOf $item [dict get $res base]] $text 1
        # The lease keeps a branch that got a new push during the land.
        if {[dict get $item branch] ne ""} {catch {dev::git push -q --force-with-lease=refs/heads/[dict get $item branch]:[dict get $item commit] origin --delete [dict get $item branch]}}
        puts "land: [dict get $item ref] landed in $sha ($mode, [expr {$secs / 60}] min)"
    }
}

# Comments on the issues of an item that did not land, keeps its branch,
# and records its commit, so that -watch does not land it again.
proc dev::land::refused {item res why} {
    set dir [file join [gitdir] dev-land]
    set commit [dict get $item commit]
    set base [dev::git rev-parse origin/main]
    set failed [lmap {n s} [states [dict get $res lines]] {if {$s ne "fail" || $n in [dict get $res onMain]} continue; set n}]
    set text "The land of `[dict get $item ref]` ([string range $commit 0 9]) failed on main [string range $base 0 9]: $why"
    if {[llength $failed]} {append text " ([join $failed {, }])"}
    append text ". The branch stays. Fix it and push it again."
    if {[llength [dict get $res lines]]} {append text "\n\n[table [dict get $res lines] [dict get $res onMain]]"}
    tell $dir [issuesOf $item $base] $text 0
    if {!$::dev::land::quiet} {dev::write [file join $dir failed] "$commit\n" a}
    puts "land: [dict get $item ref] failed: $why[expr {[llength $failed] ? " ([join $failed {, }])" : ""}]"
}

# Lands a stack with the checks. When the stack fails, it splits the
# stack in two halves and lands each half (a bisection), so that only the
# branches with a failure stay.
proc dev::land::stack {items o} {
    if {![llength $items]} return
    set start [clock seconds]
    set res [attempt $items $o full]
    set secs [expr {[clock seconds] - $start}]
    switch [dict get $res result] {
        landed {landed $items $res full $secs}
        dry {puts "land: [names $items] passed (-dry: no push)"}
        conflict {
            set i [dict get $res index]
            refused [lindex $items $i] $res [dict get $res message]
            stack [lreplace $items $i $i] $o
        }
        failed {
            if {[llength $items] == 1} {
                if {[dict get $o dry]} {puts "land: [names $items] failed (-dry)"; return}
                refused [lindex $items 0] $res "the checks failed"
                puts "land: logs: [file join [gitdir] dev-land logs]"
                return
            }
            set half [expr {[llength $items] / 2}]
            puts "land: the stack failed: bisect it"
            stack [lrange $items 0 $half-1] $o
            stack [lrange $items $half end] $o
        }
        wait {puts "land: [names $items]: land again when GitHub answers"}
        moved {
            foreach item $items {refused $item $res "main moved in each of [dict get $o tries] runs"}
        }
    }
}

# Lands the refs: each branch of the fast path alone after a compile
# check, then the other refs as one stack with the checks.
proc dev::land::many {refs o} {
    set dir [file join [gitdir] dev-land]
    set lock [lock $dir [join $refs]]
    try {
        set cache [cacheDir]
        file mkdir $cache
        prune $cache 30
        set items {}
        foreach ref $refs {
            if {[catch {resolve $ref} item]} {puts "land: $ref: $item"; continue}
            lappend items $item
        }
        dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
        set main [dev::git rev-parse origin/main]
        set full {}
        foreach item $items {
            if {[dict get $o full] || ![fast $item $main]} {lappend full $item; continue}
            set start [clock seconds]
            set res [attempt [list $item] $o build]
            set secs [expr {[clock seconds] - $start}]
            switch [dict get $res result] {
                landed {landed [list $item] $res build $secs}
                dry {puts "land: [names [list $item]] passed the fast path (-dry: no push)"}
                conflict {refused $item $res [dict get $res message]}
                failed {refused $item $res "the compile check failed"}
                wait {puts "land: [names [list $item]]: land again when GitHub answers"}
                moved {lappend full $item}
            }
            dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
            set main [dev::git rev-parse origin/main]
        }
        stack $full $o
    } finally {
        file delete -force $lock
    }
}

# The check of main after the lands, in the background: a process of
# `./dev land -main FROM` builds main and runs the land checks of the
# changes since FROM, the last commit of main that passed. A red main
# writes GITDIR/dev-land/red, and -watch lands nothing while it is there.
# `./dev land REF` still lands a fix by hand. The next check that passes
# deletes the file.
proc dev::land::mainCheck {o} {
    set dir [file join [gitdir] dev-land]
    file mkdir $dir
    set pidf [file join $dir main-check.pid]
    if {[file exists $pidf] && [alive [string trim [dev::read $pidf]]]} return
    set greenf [file join $dir green]
    set main [dev::git rev-parse origin/main]
    if {![file exists $greenf]} {dev::write $greenf $main; return}
    set green [string trim [dev::read $greenf]]
    if {$green eq $main} return
    set cmd [list [info nameofexecutable] [file join [dev::path [dev::git rev-parse --show-toplevel]] tools dev.tcl] land -main $green]
    if {[dict get $o wrap] ne ""} {lappend cmd -wrap [dict get $o wrap]}
    set pid [exec {*}$cmd >> [file join $dir main-check.log] 2>@1 &]
    dev::write $pidf $pid
    puts "land: check main [string range $main 0 9] (since [string range $green 0 9]) in the background: process $pid"
}

# Stops the check of main in the background, and each process under it.
# The next check starts again from the last green commit.
proc dev::land::stopMainCheck {} {
    set pidf [file join [gitdir] dev-land main-check.pid]
    if {![file exists $pidf]} return
    set pid [string trim [dev::read $pidf]]
    if {[alive $pid]} {
        set all [list $pid]
        for {set i 0} {$i < [llength $all]} {incr i} {
            catch {lappend all {*}[exec pgrep -P [lindex $all $i]]}
        }
        foreach p $all {catch {exec kill -TERM $p}}
        puts "land: a land waits: stop the check of main (process $pid)"
    }
    file delete $pidf
}

# The body of -main: checks origin/main against FROM.
proc dev::land::checkMain {from o} {
    set dir [file join [gitdir] dev-land]
    set wt [file join [workRoot] ztcl-land-check]
    set wrap [expr {[dict get $o wrap] eq "" ? "" : "[dict get $o wrap] "}]
    set dev [expr {$::tcl_platform(platform) eq "windows" ? $::dev::land::devCmd : "./dev"}]
    dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    set main [dev::git rev-parse origin/main]
    puts "land: check main [string range $main 0 9] since [string range $from 0 9] at [clock format [clock seconds] -format %H:%M]"
    try {
        dropTree $wt
        dev::git worktree add -q --detach $wt $main
        linkCache $wt [cacheDir]
        lassign [stream $wt "${wrap}zig build"] code lines
        if {$code == 0} {lassign [stream $wt "${wrap}$dev check run -changed $from -land"] code lines}
        set onMain {}
        if {$code != 0} {
            set failed [dict keys [dict filter [states $lines] value fail]]
            set real [lmap n $failed {if {![dict exists $::dev::check::checks $n]} continue; set n}]
            # A check that failed at FROM too is not a new break.
            set onMain [dict keys [dict filter [onMain $dir $from $real [cacheDir] $wrap $dev] value fail]]
            if {[llength $failed] && [llength $onMain] == [llength $failed]} {set code 0}
        }
    } finally {
        dropTree $wt
    }
    set red [file join $dir red]
    if {$code != 0 && ![llength [dict keys [dict filter [states $lines] value fail]]]} {
        # No check failed: the run itself failed, such as a main with no
        # option -land yet. Main is not red, and not green either.
        puts "land: the check of main [string range $main 0 9] did not run: [lindex $lines end]"
        return
    }
    if {$code == 0} {
        dev::write [file join $dir green] $main
        file delete $red
        puts "land: main [string range $main 0 9] is green"
        return
    }
    set failed [lmap {n s} [states $lines] {if {$s ne "fail" || $n in $onMain} continue; set n}]
    set text "Main is red at [string range $main 0 9] after the lands since [string range $from 0 9] ([join $failed {, }]). The lander stops until a fix lands with `./dev land REF`.\n\n[table $lines $onMain]"
    if {![file exists $red]} {tell $dir [issues [gitdir] $from $main] $text 0}
    dev::write $red "$main [join $failed]\n"
    puts "land: main [string range $main 0 9] is red: [join $failed {, }]"
}

dev::sub land "" {
    Land a branch on main: merge it into origin/main, check it, and push it
    to main. A pushed branch land/NAME whose files main did not change
    since its base lands after a compile check only. Other refs land as
    one stack with the checks of their changed areas, the unit tests, and
    the wasm build for a change of src/. It comments on the issues of the
    commits. It is the only way to main (AGENTS.md).
} {
    ref...   ""    "local branches or commits, or pushed branches land/NAME (with -dry and no ref: the current branch)"
    -watch   flag  "land the pushed branches land/NAME, oldest first, and look again each -every seconds"
    -every   60    "the seconds between two looks of -watch"
    -dry     flag  "check only: push and comment nothing"
    -full    flag  "run the checks for each ref: no fast path"
    -slow    flag  "also run the slow checks that the hourly run of main runs"
    -wrap    ""    "a command before each heavy step, such as a build slot"
    -tries   3     "the most runs of the checks when main moves"
    -keep    flag  "keep the worktree at the end"
    -main    ""    "check origin/main against this commit, the last one that passed (the background check of -watch)"
} {
    if {[auto_execok gh] eq ""} {dev::fail "no gh on the PATH"}
    set o [dict create dry $dry full $full slow $slow wrap $wrap tries $tries keep $keep]
    # A dry run comments on no issue, records no failure, and writes no
    # line of the record of the lander builds.
    set ::dev::land::quiet $dry
    if {$main ne ""} {dev::land::checkMain $main $o; return}
    if {!$watch} {
        # ./dev land -dry with no ref checks the current branch, as the
        # lander would: the author runs it before a push of land/NAME.
        if {![llength $ref] && $dry} {set ref [list [dev::git rev-parse HEAD]]}
        if {![llength $ref]} {dev::fail "give a branch or a commit: ./dev land REF"}
        dev::land::many $ref $o
        return
    }
    set dir [file join [dev::land::gitdir] dev-land]
    set failedFile [file join $dir failed]
    set redFile [file join $dir red]
    puts "land: watch origin for branches land/NAME, each $every s"
    set said ""
    while 1 {
        if {[catch {dev::git fetch -q --prune origin +refs/heads/land/*:refs/remotes/origin/land/* +refs/heads/main:refs/remotes/origin/main} err]} {
            puts "land: fetch failed: $err"
        }
        set failed [expr {[file exists $failedFile] ? [split [dev::read $failedFile] \n] : {}}]
        set refs [dev::git for-each-ref --sort=committerdate {--format=%(refname:lstrip=3) %(objectname)} refs/remotes/origin/land]
        set todo {}
        foreach {name sha} [split $refs " \n"] {
            if {$name eq "" || $sha in $failed} continue
            lappend todo $name
        }
        # The check of main runs only when no land waits: a land stops it,
        # so that it never holds a build slot that a land needs.
        if {!$dry} {
            if {[llength $todo]} {dev::land::stopMainCheck} else {dev::land::mainCheck $o}
        }
        if {[file exists $redFile]} {
            set red [string trim [dev::read $redFile]]
            if {$red ne $said} {puts "land: main is red ($red): no land until a fix lands with ./dev land REF"; set said $red}
            after [expr {$every * 1000}]
            continue
        }
        if {[llength $todo] && [catch {dev::land::many $todo $o} err]} {
            puts "land: [join $todo {, }]: $err"
        }
        after [expr {$every * 1000}]
    }
}
