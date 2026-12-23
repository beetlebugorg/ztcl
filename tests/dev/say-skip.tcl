# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the comment of a skip of the lander (dev::lander::saySkip of
# tools/dev/lander/pass.tcl), with stand-ins for git and gh:
#
# - a branch whose commits name issues gets a comment on each issue;
# - a branch that names no issue gets a comment on its tip commit.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/say-skip.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev { variable top }
set dev::top $top
source [file join $top tools/dev/lib/base.tcl]
source [file join $top tools/dev/lander/pass.tcl]
set fails 0

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

set issues {}
set calls {}
namespace eval dev::lander {
    proc slug {repo} { return OWNER/REPO }
    proc git {c args} {
        if {[lindex $args 0] eq "rev-parse"} { return [expr {[lindex $args 1] eq "--short=10" ? "abc1234567" : "abc1234567890"}] }
        return base
    }
    proc issuesOf {c from to} { return $::issues }
    proc exec {args} { lappend ::calls [lrange $args 0 3]; return "" }
}

set issues {12 34}
dev::lander::saySkip {} ztcl land/x conflict
check "issues" $calls {{gh issue comment 12} {gh issue comment 34}}

set issues {}
set calls {}
dev::lander::saySkip {} ztcl land/x conflict
check "no issue: the tip commit" $calls {{gh api repos/OWNER/REPO/commits/abc1234567890/comments -f}}

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
