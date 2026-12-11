# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev merge N: the only merge path of a pull request (AGENTS.md). It
# checks the pull request on the newest main, and merges it only when
# each check passes.
#
#   ./dev merge 2301          check and merge the pull request 2301
#   ./dev merge 2301 -dry     check only: no push, no merge, no comment
#   ./dev merge 2301 -slow    also the slow checks of the hourly run
#
# The steps:
#
# 1. Take the lock of the repo: the file GITDIR/dev-merge/lock, where
#    GITDIR is the common git folder of each worktree. A second merge on
#    the same machine waits for it. A lock of a process that is gone is
#    stale, and the next merge takes it.
# 2. Fetch main and the head of the pull request. Make a temp worktree
#    GITDIR/dev-merge/wt-N at the head, and rebase it on origin/main. A
#    conflict, or a merge commit in the branch, stops the merge.
# 3. Build the `ztcl` program in the worktree, then run
#    `./dev check run -changed origin/main -merge`: the checks of the
#    areas of the changed files, the unit tests always, and the wasm
#    build for a change of src/ (tools/dev/check.tcl). The Zig cache is
#    GITDIR/dev-merge/cache, so the next merge builds only what changed.
#    A cache of more than 16 GB starts again.
# 4. Fetch main again. When main moved during the checks, for example by
#    a merge from another machine, go back to step 2 (at most -tries
#    times).
# 5. Push the rebased branch with --force-with-lease, and merge it with
#    `gh pr merge N --rebase --match-head-commit SHA`.
# 6. Post one comment on the pull request: each check with its state and
#    its time, the commit of main, and the total time. A failed run
#    posts its comment too, and merges nothing.

dev::command merge "Check a pull request on the newest main, then merge it by rebase: the only merge path."

namespace eval dev::merge {}

# The common git folder of the tree, as an absolute path.
proc dev::merge::gitdir {} {
    file normalize [dev::path [dev::git rev-parse --git-common-dir]]
}

# 1 when the process `pid` of this host runs.
proc dev::merge::alive {pid} {
    if {![string is integer -strict $pid]} {return 0}
    if {$::tcl_platform(platform) eq "windows"} {
        return [expr {![catch {exec tasklist /FI "PID eq $pid" /NH} out] && [string match "*$pid*" $out]}]
    }
    expr {![catch {exec kill -0 $pid}]}
}

# Takes the lock of the repo, and waits while another merge holds it.
# The lock is a file that only one process can make (EXCL).
proc dev::merge::lock {dir pr} {
    file mkdir $dir
    set lock [file join $dir lock]
    set said 0
    while {[catch {open $lock {WRONLY CREAT EXCL}} ch]} {
        set who ""
        catch {set who [string trim [dev::read $lock]]}
        lassign $who pid host
        if {$host eq [info hostname] && ![alive $pid]} {
            puts "merge: the lock of process $pid is stale: take it"
            file delete -force $lock
            continue
        }
        if {!$said} {puts "merge: wait for the merge that holds the lock: $who"; set said 1}
        after 15000
    }
    puts $ch "[pid] [info hostname] $pr [clock format [clock seconds] -format %H:%M:%S]"
    close $ch
    return $lock
}

# The fields of the pull request, from gh.
proc dev::merge::view {pr} {
    set jq {[.state, .headRefName, .headRefOid, .baseRefName, .isCrossRepository, .title] | @tsv}
    if {[catch {exec gh pr view $pr --json state,headRefName,headRefOid,baseRefName,isCrossRepository,title --jq $jq} line]} {
        dev::fail "no PR $pr: [lindex [split $line \n] 0]"
    }
    lassign [split $line \t] state head oid base cross title
    dict create state $state head $head oid $oid base $base cross $cross title $title
}

# Runs a command in the folder `dir`, prints each line of its output,
# and gives {exit-code lines}.
proc dev::merge::stream {dir command} {
    set here [pwd]
    cd $dir
    set ch [open "|$command 2>@1" r]
    cd $here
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

# Makes the worktree `wt` at the head of the pull request, rebased on
# origin/main. Gives the commit of main.
proc dev::merge::prepare {wt ref} {
    dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    set base [dev::git rev-parse origin/main]
    if {[file exists $wt]} {
        catch {dev::git worktree remove --force $wt}
        file delete -force $wt
    }
    dev::git worktree prune
    dev::git worktree add -q --detach $wt $ref
    if {[catch {exec git -C $wt rebase -q $base} msg]} {
        catch {exec git -C $wt rebase --abort}
        error "the branch does not rebase on main: rebase it by hand and push it ($msg)"
    }
    if {[exec git -C $wt rev-list --merges $base..HEAD] ne ""} {
        error "the branch has a merge commit: AGENTS.md wants a rebase"
    }
    return $base
}

# The text of the comment: a row for each check of the run.
proc dev::merge::comment {pr result base tries secs lines} {
    set rows {}
    set notes {}
    foreach line $lines {
        if {[regexp {^(ok|FAIL|fail|skip|timeout)\s+(\S+)\s+(.*)$} $line - state name rest]} {
            set time [expr {[regexp {^(\d+) s} $rest - s] ? "$s s" : ""}]
            set why [string trim [regsub {^\d+ s\s*} $rest ""]]
            lappend rows "| $name | [string tolower $state] | $time | [string map {| /} $why] |"
        } elseif {[regexp {^(later:|check:|merge:)} $line]} {
            lappend notes $line
        }
    }
    set text "`./dev merge $pr`: **$result**, on main [string range $base 0 9], in [expr {$secs / 60}] min [expr {$secs % 60}] s"
    if {$tries > 1} {append text " ($tries runs: main moved)"}
    append text "\n\n| Check | State | Time | Note |\n|---|---|---|---|\n[join $rows \n]\n"
    if {[llength $notes]} {append text "\n[join $notes \n]\n"}
    return $text
}

dev::sub merge "" {
    Check a pull request on the newest main and merge it by rebase: the
    checks of its changed areas, the unit tests, and the wasm build for a
    change of src/. It pushes the rebased branch, merges it, and posts
    the checks with their times as a comment. It is the only merge path
    (AGENTS.md).
} {
    pr       ""    "the number of the pull request"
    -dry     flag  "check only: push, merge, and comment nothing"
    -slow    flag  "also run the slow checks that the hourly run of main runs"
    -skip    ""    "do not run these checks (a list)"
    -wrap    ""    "a command before each heavy step, such as a build slot"
    -tries   3     "the most runs of the checks when main moves"
    -keep    flag  "keep the worktree at the end"
} {
    if {![string is integer -strict $pr]} {dev::fail "give the number of a pull request: ./dev merge N"}
    if {[auto_execok gh] eq ""} {dev::fail "no gh on the PATH"}
    set v [dev::merge::view $pr]
    if {[dict get $v state] ne "OPEN"} {dev::fail "PR $pr is [dict get $v state]"}
    if {[dict get $v base] ne "main"} {dev::fail "PR $pr goes to [dict get $v base], not main"}
    if {[dict get $v cross]} {dev::fail "PR $pr is from a fork: merge it by hand"}
    set head [dict get $v head]
    set dir [file join [dev::merge::gitdir] dev-merge]
    set lock [dev::merge::lock $dir $pr]
    set wt [file join $dir wt-$pr]
    set start [clock seconds]
    set ok 0
    try {
        # The Zig cache of each merge of this machine, so a merge builds
        # only what changed since the last one.
        # A cache of more than 16 GB starts again, so the disk does not fill.
        set cache [file join $dir cache]
        if {[file isdirectory $cache] && ![catch {exec du -sm $cache} du] && [lindex $du 0] > 16384} {
            puts "merge: the Zig cache has [lindex $du 0] MB: delete it"
            file delete -force $cache
        }
        file mkdir $cache
        set ref refs/dev-merge/$pr
        set wrap [expr {$wrap eq "" ? "" : "$wrap "}]
        set dev [expr {$::tcl_platform(platform) eq "windows" ? "cmd /c dev.cmd" : "./dev"}]
        for {set try 1} {$try <= $tries} {incr try} {
            dev::git fetch -q origin +refs/heads/$head:$ref
            set oid [dev::git rev-parse $ref]
            if {$try == 1 && $oid ne [dict get $v oid]} {
                dev::fail "the head of PR $pr moved while it started: run again"
            }
            set base [dev::merge::prepare $wt $ref]
            # The Zig cache of the worktree is the cache of the merges: a
            # link where the host allows one, else the variable of Zig
            # and a folder of its own for the tools that write there.
            if {[catch {file link -symbolic [file join $wt .zig-cache] $cache}]} {
                set ::env(ZIG_LOCAL_CACHE_DIR) $cache
                file mkdir [file join $wt .zig-cache]
            }
            puts "merge: PR $pr ($head) on main [string range $base 0 9], run $try"
            lassign [dev::merge::stream $wt "${wrap}zig build"] code lines
            if {$code == 0} {
                set opts [list -changed origin/main -merge]
                if {$slow} {lappend opts -slow}
                if {$skip ne ""} {lappend opts -skip $skip}
                lassign [dev::merge::stream $wt "${wrap}$dev check run $opts"] code lines
            } else {
                set lines [list "FAIL  build            zig build failed"]
            }
            dev::git fetch -q origin +refs/heads/main:refs/remotes/origin/main
            if {$code != 0 || [dev::git rev-parse origin/main] eq $base} break
            puts "merge: main moved during the checks: rebase and check again"
        }
        set sha [exec git -C $wt rev-parse HEAD]
        if {$code != 0} {
            set result failed
        } elseif {[dev::git rev-parse origin/main] ne $base} {
            set result "not merged: main moved in each of $tries runs"
            set code 1
        } elseif {$dry} {
            set result "passed (-dry: no merge)"
        } else {
            # The lease is the head that the checks started from: a push
            # by another session in the meantime stops the merge.
            exec git -C $wt push -q --force-with-lease=refs/heads/$head:$oid origin HEAD:refs/heads/$head 2>@stderr
            exec gh pr merge $pr --rebase --match-head-commit $sha >@stdout 2>@stderr
            set result merged
            set ok 1
        }
        set text [dev::merge::comment $pr $result $base [expr {min($try, $tries)}] [expr {[clock seconds] - $start}] $lines]
        if {$dry} {
            puts \n$text
        } else {
            set f [file join $dir comment-$pr.md]
            dev::write $f $text
            exec gh pr comment $pr --body-file $f >@stdout 2>@stderr
            file delete $f
        }
        if {$code != 0} {
            # The logs of the checks outlive the worktree.
            set logs [file join $dir logs-$pr]
            file delete -force $logs
            catch {file copy [file join $wt .dev runs] $logs}
            dev::fail "PR $pr: $result (logs: $logs)"
        }
    } finally {
        if {!$keep && [file exists $wt]} {
            catch {dev::git worktree remove --force $wt}
            file delete -force $wt
            catch {dev::git worktree prune}
        }
        catch {dev::git update-ref -d refs/dev-merge/$pr}
        file delete -force $lock
    }
    puts "merge: PR $pr $result in [expr {([clock seconds] - $start) / 60}] min"
}
