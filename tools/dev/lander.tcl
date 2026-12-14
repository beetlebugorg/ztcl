# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev lander: the fast lander of the land/* branches (ztcl#2408). It
# lands each branch that passes the basic checks, with no compile; the
# hourly gate compiles and tests main, and a red main lands only
# land/fix-* branches.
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
# checks, and lander/pass.tcl the pass.

foreach f {settings checks pass} {
    source [file join [file dirname [info script]] lander $f.tcl]
}

dev::command lander {
    Land the land/* branches: basic checks, no compile.
}

dev::sub lander once {
    One pass on a repository: rebase each land/* branch on main, check
    it, and push the branches that pass.
} {
    repo "" "the repository, a name of the settings (ztcl, ztk, ...)"
    -dry flag "land nothing: print what the pass would do"
} {
    set got [dev::lander::pass $repo $dry]
    if {!$dry} { puts "lander: [llength $got] landed on $repo" }
}

dev::sub lander check {
    The basic checks of the range BASE..TIP of a repository, with the
    reason of the first that fails.
} {
    repo "" "the repository, a name of the settings"
    base "" "the base of the range, such as origin/main"
    tip "" "the tip of the range, such as HEAD"
} {
    set c [dict create repo $repo dir [dev::lander::checkout $repo] base $base tip $tip]
    set why [dev::lander::basic $c]
    if {$why ne ""} { dev::fail "lander check: $why" }
    puts "lander check: ok"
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
