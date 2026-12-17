# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of dev::land::issues (tools/dev/land/parts.tcl): the issues that
# the commits of a branch name, and the ones that they close. A repo in a
# temp folder has origin git@github.com:beetlebugorg/ztk.git, so the name
# of the repo of the work is ztk:
#
# - "Closes #N", "Closes ztk#N", and "Closes beetlebugorg/ztk#N" close N;
# - "Part of ztk#N" names N and does not close it;
# - "Closes ztcl#N" and "Fixes beetlebugorg/ztcl#N" are issues of another
#   repo, and a bare "#N" is no issue.
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/land-issues.tcl
# It needs git on the PATH.

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev::land {}
source [file join $top tools dev land parts.tcl]

set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] land-issues-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}
proc git {args} { exec git -C $::tmp {*}$args }

git init -q
git config user.name Test
git config user.email test@example.com
git remote add origin git@github.com:beetlebugorg/ztk.git
git commit -q --allow-empty -m base
set base [git rev-parse HEAD]
foreach msg {
    "One\n\nCloses #12"
    "Two\n\nCloses ztk#13"
    "Three\n\nCloses beetlebugorg/ztk#14"
    "Four\n\nCloses ztcl#15"
    "Five\n\nPart of ztk#16"
    "Six\n\nFixes beetlebugorg/ztcl#17 and see #18"
} {
    git commit -q --allow-empty -m [subst -nocommands -novariables $msg]
}
set got [dev::land::issues $tmp $base HEAD]
check "the issues of the work, sorted" [lsort -integer [dict keys $got]] {12 13 14 16}
foreach n {12 13 14} { check "#$n closes" [dict get $got $n] 1 }
check "#16 is part of the work" [dict get $got 16] 0
check "the repo name" [dev::land::repoName $tmp] ztk

file delete -force $tmp
puts [expr {$fails ? "$fails failed" : "all passed"}]
exit [expr {$fails > 0}]
