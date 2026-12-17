# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev start N: the start of the work on issue N (AGENTS.md). Unfinished
# work lives only as a branch park/N-NAME of origin, so the next session
# continues it and does not do it again.
#
#   ./dev start 2301                 the worktree for issue 2301
#   ./dev start 2301 -name zlib      a new branch issue-2301-zlib
#
# It prints the branches of origin for the issue: park/N-*, and each
# branch land/*, wip/*, or wrapup/* with a commit that names #N. Then it
# prints the last 3 comments of the issue. When a branch park/N-* exists,
# it makes the worktree from the newest one, rebased on origin/main.
# Else it makes the worktree from origin/main. The .zig-cache of the
# worktree is a link to the shared cache of the repo (./dev land).

dev::command start "Start the work on an issue: its parked branch, its other branches, its last comments, and a worktree."

dev::sub start "" {
    Print the branches and the last comments of issue N, and make its
    worktree: from the newest branch park/N-* of origin, rebased on
    origin/main, else from origin/main.
} {
    n      ""  "the number of the issue"
    -name  ""  "the name of a new branch: issue-N-NAME (default issue-N)"
    -dir   ""  "the folder of the worktree (default: ztcl-N in $DEV_WORKTREES, /data/fx, or beside the main checkout)"
} {
    if {![string is integer -strict $n]} {dev::fail "give the number of an issue: ./dev start N"}
    dev::git fetch -q --prune origin +refs/heads/main:refs/remotes/origin/main \
        +refs/heads/park/*:refs/remotes/origin/park/* +refs/heads/land/*:refs/remotes/origin/land/* \
        +refs/heads/wip/*:refs/remotes/origin/wip/* +refs/heads/wrapup/*:refs/remotes/origin/wrapup/*
    set park [split [dev::git for-each-ref --sort=-committerdate --format=%(refname:lstrip=3) refs/remotes/origin/park/$n-*] \n]
    set park [lmap b $park {if {$b eq ""} continue; set b}]
    set other {}
    foreach kind {land wip wrapup} {
        foreach b [split [dev::git for-each-ref --format=%(refname:lstrip=3) refs/remotes/origin/$kind] \n] {
            if {$b eq ""} continue
            set text [dev::git log --format=%B origin/main..refs/remotes/origin/$b]
            if {[regexp "(^|\[^\\w/&\])#$n\\M" $text]} {lappend other $b}
        }
    }
    puts "issue #$n"
    foreach b $park {puts "  park   $b  [dev::git log -1 --format=%cr\ %s refs/remotes/origin/$b]"}
    foreach b $other {puts "  other  $b  [dev::git log -1 --format=%cr\ %s refs/remotes/origin/$b]"}
    if {![llength $park] && ![llength $other]} {puts "  no branch names the issue"}
    set jq {"\(.title) (\(.state))\n" + ([.comments[-3:][] | "--- \(.author.login), \(.createdAt):\n\(.body)"] | join("\n"))}
    if {![catch {exec gh issue view $n --json title,state,comments --jq $jq} text]} {puts $text}
    # The worktree, beside the main checkout.
    if {$dir eq ""} {set dir [file join [dev::land::workRoot] ztcl-$n]}
    if {[file exists $dir]} {dev::fail "$dir exists: continue there, or give -dir"}
    if {[llength $park]} {
        set from [lindex $park 0]
        set branch [string range $from 0 end]
        dev::git worktree add -q -B $branch $dir refs/remotes/origin/$from
        if {[catch {exec git -C $dir rebase -q origin/main} err]} {
            catch {exec git -C $dir rebase --abort}
            puts "start: $from does not rebase on main: rebase it by hand ($err)"
        }
        puts "start: $dir on $branch, from the parked work"
    } else {
        set branch issue-$n[expr {$name eq "" ? "" : "-$name"}]
        dev::git worktree add -q -b $branch $dir origin/main
        puts "start: $dir on $branch, from origin/main"
    }
    # The start time of the issue, for the ledger (ztcl#2520).
    catch {dev::ledger::noteStart $n}
    set cache [dev::land::cacheDir]
    file mkdir $cache
    dev::land::linkCache $dir $cache
    puts "start: park unfinished work as park/$n-NAME with a note on the issue; land with ./dev land $branch"
}
