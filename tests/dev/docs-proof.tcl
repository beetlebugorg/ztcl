# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the Docs proof of the lander (dev::lander::proof of
# tools/dev/lander/pass.tcl). Stand-ins for git and gh in the namespace
# give the state of each case, so the test needs no repository:
#
# - a failed run, with main moved, starts one new run;
# - a second failed run of the same tip of the branch starts no run;
# - a new tip of the branch starts a run again.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/docs-proof.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev { variable top }
set dev::top $top
source [file join $top tools/dev/lib/base.tcl]
source [file join $top tools/dev/lander/pass.tcl]
set fails 0
set work [file join [file dirname [file normalize [info script]]] docs-proof-[pid]]
file delete -force $work

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

# The state: the tip of the branch, the rebased commit q, the result of
# the runs, and the count of started runs.
set tip t1
set q q1
set result "completed failure"
set started 0

namespace eval dev::lander {
    proc files {c} { return docs/index.md }
    proc gitOrFail {c args} { return "if: github.ref == 'refs/heads/main'" }
    proc slug {repo} { return OWNER/REPO }
    proc workFile {args} { file join $::work {*}$args }
    proc git {c args} {
        switch -- [lindex $args 0] {
            rev-parse { return [expr {[lindex $args end] eq "q" ? $::q : $::tip}] }
            default { return "" }
        }
    }
    proc exec {args} {
        if {[lrange $args 0 2] eq {gh workflow run}} { incr ::started; return "" }
        return [expr {$::started ? $::result : ""}]
    }
}
set c {repo ztcl dry 0}

check "first run starts" [dev::lander::proof $c land/x] "docs run started"
check "the run fails, main has not moved" [dev::lander::proof $c land/x] "docs run failed on check/land/x"
set q q2
check "main moved: one new run" [dev::lander::proof $c land/x] "docs run started"
check "runs started" $started 2
set q q3
check "a second failure starts no run" [dev::lander::proof $c land/x] \
    "docs run failed twice on check/land/x: no new run until a new tip of land/x"
check "also on the next pass" [dev::lander::proof $c land/x] \
    "docs run failed twice on check/land/x: no new run until a new tip of land/x"
check "runs started" $started 2
set tip t2
check "a new tip starts again" [dev::lander::proof $c land/x] "docs run started"
check "runs started" $started 3

file delete -force $work
if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
