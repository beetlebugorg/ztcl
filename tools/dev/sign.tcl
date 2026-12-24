# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The signatures of the commits that land, for ./dev land and ./dev lander.
#
# A lander merges a branch and never makes a commit again, so each commit on
# main has the signature of its author. GitHub makes the merge and signs it, on
# a branch lander/N of its own, so the lander has no key. The merge counts only
# when its parents are the last one and the branch, GitHub signed it, and its
# tree is the tree of the merge of this lander.
#
# An error has one of three codes:
#   LAND ASK     GitHub gives no answer: the branch waits for the next pass
#   LAND MERGE   the merge is not right: the author hears of it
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

# Lets GitHub merge the ITEMS, a list of {NAME COMMIT}, into BASE, one after the
# other, and gives the last merge. DIR has the merges that the checks saw. Main
# does not change here.
proc dev::sign::merged {dir items base} {
    if {[standIn $dir]} {
        if {[info exists ::env(DEV_LAND_FAKE_MERGE)]} {return -code error -errorcode {LAND MERGE} $::env(DEV_LAND_FAKE_MERGE)}
        return [exec git -C $dir rev-parse HEAD]
    }
    set slug [slug $dir]
    set q lander/[clock milliseconds]-[pid]
    ask -X POST repos/$slug/git/refs -f ref=refs/heads/$q -f sha=$base --jq .object.sha
    try {
        set at $base
        foreach item $items {
            lassign $item name commit
            set sha [ask -X POST repos/$slug/merges -f base=$q -f head=$commit -f commit_message=[message $dir $name $commit] --jq .sha]
            set short [string range $sha 0 9]
            if {![regexp {^[0-9a-f]{40}$} $sha]} {return -code error -errorcode {LAND MERGE} "GitHub made no merge of [string range $commit 0 9]"}
            if {[catch {exec git -C $dir fetch -q origin $sha 2>@1}]} {return -code error -errorcode {LAND ASK} "GitHub gives no answer"}
            # Only a merge of these two, in this order: the first parents are
            # the list of the lands.
            if {[exec git -C $dir log -1 --format=%P $sha] ne "$at $commit"} {return -code error -errorcode {LAND MERGE} "the merge $short of GitHub has other parents"}
            if {[ask repos/$slug/commits/$sha --jq .commit.verification.verified] ne "true"} {return -code error -errorcode {LAND MERGE} "the merge $short of GitHub has no valid signature"}
            set at $sha
        }
        if {[exec git -C $dir rev-parse $at^{tree}] ne [exec git -C $dir rev-parse HEAD^{tree}]} {return -code error -errorcode {LAND MERGE} "the merge $short of GitHub has another tree than the checks saw"}
        return $at
    } finally {
        catch {exec gh api -X DELETE repos/$slug/git/refs/heads/$q 2>@1}
    }
}
