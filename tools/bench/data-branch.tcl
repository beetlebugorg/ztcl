# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Adds one file of a night to the branch bench-data of origin, as
# DIR/YYYY-MM-DD.tsv, for the nightly workflows.
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock,env --tclsh tools/bench/data-branch.tcl DIR FILE "SUBJECT"
#
# The branch has only the files of the nights; the script makes it when
# it is not there. Two jobs write to it, so a push that loses the race
# takes the new head and tries again, three times at most.

if {$argc != 3} {
    puts stderr "usage: tools/bench/data-branch.tcl DIR FILE SUBJECT"
    exit 2
}
lassign $argv dir file subject
set day [clock format [clock seconds] -format %Y-%m-%d -timezone :UTC]
set bot {-c user.name=github-actions[bot] -c user.email=41898282+github-actions[bot]@users.noreply.github.com}

# Runs git and gives its output.
proc git {args} {exec git {*}$args 2>@stderr}
proc gitq {args} {exec git {*}$args 2>/dev/null}

for {set try 1} {$try <= 3} {incr try} {
    if {[catch {gitq worktree remove --force data}]} {file delete -force data}
    git worktree prune
    if {![catch {gitq fetch -q origin bench-data}]} {
        git worktree add -q data FETCH_HEAD
    } else {
        git worktree add -q --detach data
        git -C data checkout -q --orphan bench-data
        if {![catch {gitq -C data rm -rq --cached .}]} {git -C data clean -fdxq}
    }
    file mkdir data/$dir
    file copy -force $file data/$dir/$day.tsv
    git -C data add $dir
    git -C data {*}$bot commit -qm "$subject of $day"
    if {![catch {git -C data push -q origin HEAD:bench-data}]} {exit 0}
    exec sleep 10
}
exit 1
