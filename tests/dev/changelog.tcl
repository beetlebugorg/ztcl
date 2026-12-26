# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of tools/docs/changelog.tcl in a copy of the tool with three
# entries: the print and a release leave out the entry with the line
# <!-- notes: no -->, and the release moves all three files.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/changelog.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}
proc put {path text} {
    file mkdir [file dirname $path]
    set f [open $path wb]; puts -nonewline $f $text; close $f
}
proc get {path} {
    set f [open $path rb]; set t [read $f]; close $f; return $t
}

set dir [file join $top .zig-cache changelog-test-[pid]]
file delete -force $dir
file mkdir [file join $dir tools docs]
file copy [file join $top tools docs changelog.tcl] [file join $dir tools docs changelog.tcl]
put $dir/changes/README.md "# Changes\n"
put $dir/changes/12-one.md "- **One** (#12): a change.\n<!-- area: Core -->\n"
put $dir/changes/13-two.md "- **Two** (#13): another change.\n"
put $dir/changes/lander-tool.md "- **A tool of the lander.**\n<!-- notes: no -->\n"
put $dir/CHANGELOG.md "# Changelog\n\n## Unreleased\n\n## v1.0.0 (2026-01-01)\n\n- Old.\n"
set exe [info nameofexecutable]
set tool [file join $dir tools docs changelog.tcl]

set out [exec $exe --allow file,channels --tclsh $tool]
check "print" [regexp -all -line {^- } $out] 2
check "print leaves out notes: no" [string match "*lander*" $out] 0

set said [exec $exe --allow file,channels --tclsh $tool --release 1.1.0]
check "release says" $said "changelog: 2 entries in CHANGELOG.md, 1 with notes: no, and all 3 in changes/1.1.0/"
set log [get $dir/CHANGELOG.md]
check "release entries" [regexp -all -line {^- \*\*(One|Two)\*\*} $log] 2
check "release leaves out notes: no" [string match "*lander*" $log] 0
check "release moves each file" [lsort [lmap p [glob -directory $dir/changes/1.1.0 *.md] {file tail $p}]] {12-one.md 13-two.md lander-tool.md}

file delete -force $dir
if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
