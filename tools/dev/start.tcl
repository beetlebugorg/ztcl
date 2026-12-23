# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev start N: the start of the work on issue N (AGENTS.md). Unfinished
# work lives only as a branch KIND/N-WHAT-CHANGES of origin, so the next
# session continues it and does not do it again.
#
#   ./dev start 2301 -name zlib-reads-gzip-streams
#                                    a new branch fix/2301-zlib-reads-gzip-streams
#   ./dev start 2301 -kind speed -name ...   a new branch speed/2301-...
#   ./dev start 2301                 the worktree of the work on issue 2301
#
# The name of a branch says what the work changes (Jeremy, 2026-12-23):
# KIND/NUMBER-WHAT-CHANGES, with KIND one of fix, feature, speed, docs,
# or tool, then three to six words in small letters, with no name of an
# agent and no counter at the end. A second try goes on in the same
# branch. To land, the same commits go to land/KIND-NUMBER-WHAT-CHANGES.
#
# It prints the branches of origin for the issue: KIND/N-* of each kind,
# the older park/N-*, and each branch land/*, wip/*, or wrapup/* with a
# commit that names #N. Then it prints the last 3 comments of the issue.
# When a branch KIND/N-* or park/N-* exists, it makes the worktree from
# the newest one, rebased on origin/main, and the branch keeps its name.
# Else it makes the worktree of a new branch from origin/main. The
# .zig-cache of the worktree is a link to the shared cache of the repo
# (./dev land).

namespace eval dev::start {
    # The kinds of a branch, in the order of the help.
    variable kinds {fix feature speed docs tool}
}

# Why NAME is no good as the WHAT-CHANGES of a branch, or "".
proc dev::start::badName {name} {
    if {![regexp {^[a-z0-9]+(-[a-z0-9]+)*$} $name]} {
        return "use small letters, digits, and - only"
    }
    set words [llength [split $name -]]
    if {$words < 3 || $words > 6} {
        return "say what changes in three to six words, such as zlib-reads-gzip-streams ($words now)"
    }
    if {[regexp -- {-[0-9]+$} $name]} {
        return "no counter at the end: a second try goes on in the same branch"
    }
    return ""
}

dev::command start "Start the work on an issue: its branch, its other branches, its last comments, and a worktree."

dev::sub start "" {
    Print the branches and the last comments of issue N, and make its
    worktree: from the newest branch KIND/N-* or park/N-* of origin,
    rebased on origin/main, else a new branch KIND/N-NAME from
    origin/main.
} {
    n      ""  "the number of the issue"
    -name  ""  "what the work changes, in three to six words: the new branch KIND/N-NAME"
    -kind  fix "the kind of a new branch: fix, feature, speed, docs, or tool"
    -dir   ""  "the folder of the worktree (default: ztcl-N in $DEV_WORKTREES, /data/fx, or beside the main checkout)"
} {
    if {![string is integer -strict $n]} {dev::fail "give the number of an issue: ./dev start N"}
    set kinds $::dev::start::kinds
    if {$kind ni $kinds} {dev::fail "-kind is one of [join $kinds {, }]"}
    set specs {}
    foreach k [list {*}$kinds park land wip wrapup] {lappend specs +refs/heads/$k/*:refs/remotes/origin/$k/*}
    dev::git fetch -q --prune origin +refs/heads/main:refs/remotes/origin/main {*}$specs
    # The work on the issue, the newest first.
    set park [split [dev::git for-each-ref --sort=-committerdate --format=%(refname:lstrip=3) \
        {*}[lmap k [list {*}$kinds park] {set k refs/remotes/origin/$k/$n-*}]] \n]
    set park [lmap b $park {if {$b eq ""} continue; set b}]
    set other {}
    foreach k {land wip wrapup} {
        foreach b [split [dev::git for-each-ref --format=%(refname:lstrip=3) refs/remotes/origin/$k] \n] {
            if {$b eq ""} continue
            set text [dev::git log --format=%B origin/main..refs/remotes/origin/$b]
            if {[regexp "(^|\[^\\w/&\])#$n\\M" $text]} {lappend other $b}
        }
    }
    puts "issue #$n"
    foreach b $park {puts "  work   $b  [dev::git log -1 --format=%cr\ %s refs/remotes/origin/$b]"}
    foreach b $other {puts "  other  $b  [dev::git log -1 --format=%cr\ %s refs/remotes/origin/$b]"}
    if {![llength $park] && ![llength $other]} {puts "  no branch names the issue"}
    set jq {"\(.title) (\(.state))\n" + ([.comments[-3:][] | "--- \(.author.login), \(.createdAt):\n\(.body)"] | join("\n"))}
    if {![catch {exec gh issue view $n --json title,state,comments --jq $jq} text]} {puts $text}
    # The worktree, beside the main checkout.
    if {$dir eq ""} {set dir [file join [dev::land::workRoot] ztcl-$n]}
    if {[file exists $dir]} {dev::fail "$dir exists: continue there, or give -dir"}
    if {![llength $park]} {
        if {$name eq ""} {dev::fail "no branch of the issue yet: give -name WHAT-CHANGES, such as -name zlib-reads-gzip-streams"}
        set why [::dev::start::badName $name]
        if {$why ne ""} {dev::fail "-name $name: $why"}
    }
    if {[llength $park]} {
        set from [lindex $park 0]
        set branch [string range $from 0 end]
        dev::git worktree add -q -B $branch $dir refs/remotes/origin/$from
        if {[catch {exec git -C $dir rebase -q origin/main} err]} {
            catch {exec git -C $dir rebase --abort}
            puts "start: $from does not rebase on main: rebase it by hand ($err)"
        }
        puts "start: $dir on $branch, from the work of origin"
    } else {
        set branch $kind/$n-$name
        dev::git worktree add -q -b $branch $dir origin/main
        puts "start: $dir on $branch, from origin/main"
    }
    # The start time of the issue, for the ledger (ztcl#2520).
    catch {dev::ledger::noteStart $n}
    set cache [dev::land::cacheDir]
    file mkdir $cache
    dev::land::linkCache $dir $cache
    puts "start: push unfinished work to $branch with a note on the issue; to land, push the same commits as land/[string map {/ -} $branch]"
}
