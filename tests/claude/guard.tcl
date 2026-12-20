# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the hook tools/claude/guard.tcl: each case gives it the JSON of
# a Bash call, as Claude Code does, and checks that it denies the call or
# lets it go. A long command puts the number and the booleans of the input
# far from its start, where the JSON reader once stopped with an error,
# and the hook then let each call go.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/claude/guard.tcl ZTCL

set ztcl [lindex $argv 0]
set guard [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] tools claude guard.tcl]

proc jstr {s} {
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n] $s]\""
}

# The answer of the hook to a Bash call with the command `cmd`: deny, or
# allow when it prints nothing.
proc verdict {cmd} {
    set json "{\"session_id\": \"s\", \"tool_name\": \"Bash\", \"tool_input\": {\"command\": [jstr $cmd], \"description\": \"d\", \"timeout\": 1800000, \"run_in_background\": false, \"dangerouslyDisableSandbox\": null}, \"cwd\": \"/tmp\", \"n\": -1.5e3}"
    set out [exec $::ztcl --allow file,channels,exec,env --tclsh $::guard pre-bash << $json]
    if {$out eq ""} {return allow}
    if {[string match {*"permissionDecision": "deny"*} $out]} {return deny}
    return "other: $out"
}

set long [string repeat "x" 4000]
# Two folders with the remote of a repo with no lander, and of ztcl.
set tmp [exec mktemp -d]
file mkdir $tmp/nl $tmp/zt
exec git -C $tmp/nl init -q
exec git -C $tmp/nl remote add origin git@github.com:beetlebugorg/tile57.git
exec git -C $tmp/zt init -q
exec git -C $tmp/zt remote add origin https://github.com/beetlebugorg/ztcl.git
set fails 0
set count 0
foreach {name cmd want} [list \
    "a short command" "ls" allow \
    "a long command" "echo $long" allow \
    "a push of a branch" "git push -u origin fix-1 # $long" allow \
    "a push to main" "git push origin main # $long" deny \
    "a force push" "git push --force origin fix-1 # $long" deny \
    "a force push with a lease" "git push --force-with-lease origin fix-1 # $long" allow \
    "a merge by squash" "gh pr merge 5 --squash # $long" deny \
    "a merge by rebase" "gh pr merge 5 --rebase # $long" deny \
    "the land command" "./dev land fix-1 # $long" allow \
    "a pull request" "gh pr create -t x -b y" deny \
    "a push of a land branch" "git push origin fix-1:land/fix-1 # $long" allow \
    "a merge after cd" "cd x && gh pr merge 5 --rebase" deny \
    "a search for the text" "grep -n 'gh pr merge' AGENTS.md" allow \
    "attribution in a commit" "git commit -m \"x\n\nCo-Authored-By: a\" # $long" deny \
    "a push to main of a repo with no lander" "cd $tmp/nl && git push origin HEAD:main" allow \
    "a push to main with git -C" "git -C $tmp/nl push origin main" allow \
    "a push to main of ztcl after cd" "cd $tmp/zt && git push origin HEAD:main" deny \
    "a force push to main of a repo with no lander" "cd $tmp/nl && git push -f origin main" deny \
    "an issue outside the org" "gh issue create -R other/repo -t x # $long" deny \
] {
    incr count
    if {[catch {verdict $cmd} got]} {set got "error: $got"}
    if {$got eq $want} {
        puts "ok   $name"
    } else {
        puts "FAIL $name: want $want, got [string range $got 0 200]"
        incr fails
    }
}
file delete -force $tmp
puts "guard: [expr {$count - $fails}] ok, $fails failed"
exit [expr {$fails > 0}]
