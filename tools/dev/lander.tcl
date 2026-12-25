# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev lander: the fast lander of the land/* branches (ztcl#2408). It
# lands each branch that passes the basic checks, with no compile; the
# gate (./dev gate) and the full run of CI each night compile and test
# main, and a red main lands only land/fix-* branches.
#
#   ./dev lander once REPO        one pass on a repository
#   ./dev lander once REPO -dry   the pass with no push, comment, or log
#   ./dev lander check REPO BASE TIP
#                                 the basic checks of a range alone
#   ./dev lander shots REPO BASE TIP N
#                                 the pictures of the comment on issue N
#   ./dev lander watch            a pass for each repository with a
#                                 waiting branch, every 60 s
#
# lander/settings.tcl has the settings of the host, lander/checks.tcl the
# checks, lander/pass.tcl the pass, and sign.tcl the signatures and the
# merges of GitHub.

foreach f {settings checks pass} {
    source [file join [file dirname [info script]] lander $f.tcl]
}

dev::command lander {
    Land the land/* branches: basic checks, no compile.
}

dev::sub lander once {
    One pass on a repository: merge each land/* branch into main, check
    it, and push the branches that pass.
} {
    repo "" "the repository, a name of the settings (ztcl, ztk, ...)"
    -dry flag "land nothing: print what the pass would do"
    -check "" "the check job of the workflow Land: check each branch, write the verdicts to this file, and push and comment nothing"
    -publish "" "the publish job of the workflow Land: land only the tips with the verdict ok in this file, and run no code of a branch"
} {
    if {$check ne "" && $publish ne ""} { dev::fail "lander once: -check or -publish, not both" }
    set mode [expr {$check ne "" ? "check" : $publish ne "" ? "publish" : ""}]
    set got [dev::lander::pass $repo $dry $mode [expr {$check ne "" ? $check : $publish}]]
    if {!$dry} { puts "lander: [llength $got] landed on $repo" }
    # The branches that only their authors can cure: the workflow Land goes
    # red on them (dev::lander::logSkips).
    set w [dev::lander::workFile waiting-$repo.txt]
    if {!$dry && $mode ne "check" && [file exists $w]} {
        foreach l [split [string trim [dev::read $w]] \n] {
            if {$l ne ""} { puts "lander: waits for its author: $l" }
        }
    }
}

dev::sub lander check {
    The basic checks of the range BASE..TIP of a repository, with the
    reason of the first that fails.
} {
    repo "" "the repository, a name of the settings"
    base "" "the base of the range, such as origin/main"
    tip "" "the tip of the range, such as HEAD"
    -dir "" "the checkout to check, such as . (default: the checkout of the settings)"
} {
    set d [expr {$dir ne "" ? [file normalize $dir] : [dev::lander::checkout $repo]}]
    set c [dict create repo $repo dir $d base $base tip $tip]
    set why [dev::lander::basic $c]
    if {$why ne ""} {
        # The text of a comment, when it says more: what cures the reason.
        set text [dev::lander::publicWhy $why]
        if {[string first "$why: " $text] == 0} { set why $text }
        dev::fail "lander check: $why"
    }
    puts "lander check: ok"
}

dev::sub lander hook {
    Writes the hook pre-push of git for this checkout: before a push of
    a branch land/NAME, it runs `./dev lander check` on the commits of
    the branch, with no compile. A branch that the lander would skip for
    a missing test, a missing changes entry, zig fmt, or another basic
    check then fails at the push, not minutes later in the lander.
} {
    repo "ztcl" "the repository, a name of the settings"
} {
    set dir [file normalize [exec git rev-parse --git-common-dir]]
    set path [file join $dir hooks pre-push]
    file mkdir [file dirname $path]
    dev::write $path [string map [list @REPO@ $repo] {#!/bin/sh
# Written by ./dev lander hook: the basic checks of the lander before a
# git push of land/NAME. Skip them with git push --no-verify.
[ -x ./dev ] || exit 0
while read lref lsha rref rsha; do
    case "$rref" in
    refs/heads/land/*)
        [ "$lsha" = 0000000000000000000000000000000000000000 ] && continue
        git fetch -q origin main 2>/dev/null
        base=$(git merge-base origin/main "$lsha") || exit 1
        ./dev lander check @REPO@ "$base" "$lsha" -dir . || exit 1 ;;
    esac
done
exit 0
}]
    file attributes $path -permissions 0755
    puts "lander hook: wrote $path"
}

dev::sub lander shots {
    The pictures that the closing comment on issue N gets for the range
    BASE..TIP: the lines "Shot: PATH" of its commits that name #N.
} {
    repo "" "the repository, a name of the settings"
    base "" "the base of the range, such as origin/main"
    tip "" "the tip of the range, such as HEAD"
    n "" "the number of the issue"
} {
    set c [dict create repo $repo dir [dev::lander::checkout $repo] base $base tip $tip]
    set slug [expr {[catch {dev::lander::slug $repo} s] ? "OWNER/REPO" : $s}]
    set sha [dev::lander::git $c rev-parse $tip]
    set md [dev::lander::shots $c $base $tip $n $slug $sha]
    if {$md ne ""} { puts $md }
}

dev::sub lander next {
    The name of the next release of a repository, as the comment on an
    issue gives it: the key next of the settings, past each name that is
    already a tag of the repository.
} {
    repo "" "the repository, a name of the settings"
} {
    puts [dev::lander::nextOf $repo]
}

dev::sub lander watch {
    Every 60 s, one pass on each repository of the settings that has a
    waiting land/* branch.
} {
    -every 60 "the seconds between two rounds"
    -once flag "one round, then stop"
} {
    while 1 {
        dict for {repo dir} [dev::lander::setting repos] {
            if {[catch {exec git -C $dir ls-remote --heads origin land/*} heads] || $heads eq ""} continue
            if {[catch {dev::lander::pass $repo} err]} {
                dev::lander::event ERROR $repo [lindex [split $err \n] 0]
            }
        }
        if {$once} break
        after [expr {$every * 1000}]
    }
}
