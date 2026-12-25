# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the gate of main, ./dev gate (tools/dev/gate.tcl, ztcl#2408), on
# a test repository with a bare origin and a step from the settings that
# needs the file ok on main:
#
# - with no ok on main, the gate is red: exit code 1, the freeze file, and
#   a RED line;
# - then the fast lander lands only land/fix-* branches that name the
#   failure (a line "Fixes main:");
# - with ok on main, the gate is green: the freeze goes, and a GREEN line.
#
# Use: ztcl --allow file,channels,exec,env,event --tclsh tests/dev/gate.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] gate-test-[pid]]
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
proc wfile {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}
proc g {dir args} { exec git -C $dir {*}$args 2>@1 }

set origin [file join $tmp origin.git]
set wc [file join $tmp wc]
exec git init -q --bare -b main $origin
exec git clone -q $origin $wc 2>@1
g $wc config user.name Test
g $wc config user.email test@example.org
wfile $wc/README.md "test repo\n"
g $wc add -A
g $wc commit -q -m "Start"
g $wc push -q origin main

set work [file join $tmp work]
wfile $tmp/settings.tcl "work [list $work]\nrepos [list [list t $wc]]\nsteps {t {{test -f ok}}}\n"
set env(DEV_LANDER) $tmp/settings.tcl
# The stand-in for the signatures and the merges of GitHub (tools/dev/sign.tcl).
set env(DEV_LAND_FAKE) 1

proc dev {args} {
    global top
    set rc [catch {exec sh $top/dev {*}$args 2>@1} out]
    return [list $rc $out]
}
proc lines {kind} {
    global work
    set f [open [file join $work lander-events.log]]
    set l [split [string trim [read $f]] \n]
    close $f
    llength [lsearch -all -glob $l "* $kind t *"]
}

lassign [dev gate once t] rc out
check "red: exit code" $rc 1
check "red: the freeze file" [file exists $work/freeze-t] 1
check "red: one RED line" [lines RED] 1

# While main is red, only a fix lands.
g $wc checkout -q -B a origin/main
wfile $wc/changes/a.md "A.\n"
g $wc add -A; g $wc commit -q -m "Add a"; g $wc push -q origin a:refs/heads/land/a
g $wc checkout -q -B fix origin/main
wfile $wc/ok "\n"
# A fix names the failure of the freeze file in a line "Fixes main:".
g $wc add -A; g $wc commit -q -m "Fix main" -m "Fixes main: of t is red"; g $wc push -q origin fix:refs/heads/land/fix-ok
dev lander once t
g $wc fetch -q origin
check "red: the fix lands" [catch {g $wc cat-file -e origin/main:ok}] 0
check "red: the other branch waits" [catch {g $wc cat-file -e origin/main:changes/a.md}] 1

lassign [dev gate once t] rc out
check "green: exit code" $rc 0
check "green: the freeze goes" [file exists $work/freeze-t] 0
check "green: one GREEN line" [lines GREEN] 1
check "green: no worktree stays" [file exists $work/gate-t] 0

# The watch loop: while main is red, a new commit on main starts a run
# within -poll seconds, not after -redwait.
proc waitFor {kind n} {
    for {set i 0} {$i < 60} {incr i} {
        if {[lines $kind] >= $n} { return 1 }
        after 500
    }
    return 0
}
g $wc checkout -q -B red origin/main
g $wc rm -q ok
g $wc commit -q -m "Break main"
g $wc push -q origin red:main
set watch [exec sh $top/dev gate watch -redwait 600 -poll 1 >& $tmp/watch.log &]
check "watch: red main seen" [waitFor RED 2] 1
wfile $wc/ok "\n"
g $wc add -A
g $wc commit -q -m "Fix main again"
g $wc push -q origin red:main
check "watch: the fix gets a run before -redwait" [waitFor GREEN 2] 1
catch {exec kill $watch}

if {!$fails} { file delete -force $tmp }
puts [expr {$fails ? "gate: $fails failed" : "gate: all passed"}]
exit [expr {$fails > 0}]
