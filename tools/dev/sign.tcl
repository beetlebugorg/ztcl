# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The signatures of the commits that land, for ./dev land and ./dev lander.
#
# The lander moves main forward to the tip of a branch and never makes a commit,
# so each commit on main keeps the signature of its author. It lands one branch
# at a time, and the tip sits on the newest main, so the push is a fast-forward.
# The lander has no key, and signs nothing.
#
# An error has one of three codes:
#   LAND ASK     GitHub gives no answer: the branch waits for the next pass
#   LAND MERGE   the branch cannot fast-forward main: the author hears of it
#   LAND RIGHTS  GitHub refuses the request, such as a token with no right to
#                merge: waiting does not help, so the lander stops and says it

namespace eval dev::sign {}

# 1 when the tests take the place of GitHub. It works only when origin is a
# folder of this machine, so it switches nothing off in a real land.
proc dev::sign::standIn {dir} {
    expr {[info exists ::env(DEV_LAND_FAKE)] && ![catch {exec git -C $dir remote get-url origin} url] && [file isdirectory $url]}
}

# The name OWNER/REPO of origin.
proc dev::sign::slug {dir} {
    set url [exec git -C $dir remote get-url origin]
    if {![regexp {github\.com[:/]([^/]+/[^/.]+?)(\.git)?/?$} $url -> s]} {error "origin is not on GitHub: $url"}
    return $s
}

# The answer of GitHub to `gh api ARGS`.
proc dev::sign::ask {args} {
    if {![catch {exec gh api {*}$args 2>@1} got]} {return $got}
    # A limit of requests passes by itself.
    if {[regexp {HTTP (4\d\d)} $got -> code] && $code ni {408 429} && ![string match -nocase "*rate limit*" $got]} {
        if {$code eq "409"} {return -code error -errorcode {LAND MERGE} "GitHub made no merge of the branch: a conflict"}
        return -code error -errorcode {LAND RIGHTS} "GitHub refuses the request ($code): [string range [string map {\n { }} $got] 0 200]"
    }
    return -code error -errorcode {LAND ASK} "GitHub gives no answer"
}

# The commits base..commit with no valid signature, as {SHA WHY}. The committer
# must be the account of the owner, as each agent signs with a key of that
# account: the author is free text. A commit that GitHub signed itself
# (web-flow) does not count: anybody with a right to write can make one on the
# website.
proc dev::sign::unsigned {dir base commit} {
    set all [lsearch -all -inline -not [split [exec git -C $dir rev-list $base..$commit] \n] ""]
    if {[standIn $dir]} {
        if {![info exists ::env(DEV_LAND_FAKE_UNSIGNED)]} return
        if {$::env(DEV_LAND_FAKE_UNSIGNED) eq "silent"} {return -code error -errorcode {LAND ASK} "GitHub gives no answer"}
        return [lmap c $all {if {[exec git -C $dir log -1 --format=%s $c] ni $::env(DEV_LAND_FAKE_UNSIGNED)} continue; list $c unsigned}]
    }
    set slug [slug $dir]
    set out {}
    foreach c $all {
        lassign [split [ask repos/$slug/commits/$c --jq {[.commit.verification.verified, .commit.verification.reason, (.committer.login // "")] | @tsv}] \t] good why who
        if {$good ni {true false}} {return -code error -errorcode {LAND ASK} "GitHub gives no answer"}
        if {$good ne "true"} {lappend out [list $c $why]} elseif {$who ne "beetlebugorg"} {lappend out [list $c "signed by $who"]}
    }
    return $out
}
proc dev::sign::words {list} {
    return "a commit has no valid signature: [join [lmap u $list {string cat [string range [lindex $u 0] 0 9] " (" [lindex $u 1] ")"}] {, }]. Its author signs it, and pushes the branch again"
}

# The message of the merge of COMMIT, the branch NAME.
proc dev::sign::message {dir name commit} {
    return "Merge [regsub {^land/} $name {}]: [exec git -C $dir log -1 --format=%s $commit]"
}

# Merges COMMIT into the HEAD of the worktree DIR, for the checks. The merge has
# the date of the commit, so the same two commits give the same merge at each
# pass. Gives "", or the files with a conflict, or "?" for another error of git.
proc dev::sign::merge {dir name commit} {
    set at [exec git -C $dir log -1 --format=%cI $commit]
    if {![catch {exec env GIT_AUTHOR_DATE=$at GIT_COMMITTER_DATE=$at git -C $dir -c commit.gpgsign=false -c rerere.enabled=false merge -q --no-ff --no-edit -m [message $dir $name $commit] $commit 2>@1}]} {return ""}
    set left [split [exec git -C $dir diff --name-only --diff-filter=U] \n]
    catch {exec git -C $dir merge --abort 2>@1}
    return [expr {[llength $left] ? $left : "?"}]
}

# Fast-forwards main to the tip of one branch: the lander makes no commit, so
# each commit on main keeps the signature of its author. ITEMS is a list of one
# {NAME COMMIT}, and BASE is origin/main, an ancestor of the tip, so the push
# moves main forward with no merge. DIR holds the merge the checks saw, whose
# tree equals the tip's tree. More than one branch at a time, or a branch that
# is not on the newest main, cannot fast-forward: the author brings their own
# commits onto the newest main.
proc dev::sign::merged {dir items base} {
    if {[llength $items] != 1} {
        return -code error -errorcode {LAND MERGE} "the lander lands one branch at a time: land one land/ branch, and the next in the pass after it"
    }
    lassign [lindex $items 0] name commit
    if {[catch {exec git -C $dir merge-base --is-ancestor $base $commit}]} {
        return -code error -errorcode {LAND MERGE} "`$name` is not on the newest main: put your own commits on top of it, by a rebase or a signed merge of origin/main into the branch, and push it again"
    }
    if {[exec git -C $dir rev-parse $commit^{tree}] ne [exec git -C $dir rev-parse HEAD^{tree}]} {
        return -code error -errorcode {LAND MERGE} "`$name` does not fast-forward to the tree the checks saw: put your own commits on the newest main and push it again"
    }
    return $commit
}
