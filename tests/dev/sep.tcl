# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of ./dev sep (tools/dev/sep.tcl): the footprint of a branch by
# function, the distance of two branches that change the same function,
# the same file only, and other files, the loss of separation with its
# exit code, and the order to land.
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/sep.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] sep-test-[pid]]
file delete -force $tmp
file mkdir $tmp/repo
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
proc g {args} { exec git -C $::tmp/repo {*}$args 2>@1 }

# A base with two files of three functions each, then three branches:
# a and b change the same function of a.zig, c changes b.zig only.
set body ""
foreach n {one two three} { append body "fn ${n}() void {\n    x();\n    y();\n    z();\n}\n\n" }
wfile $tmp/repo/src/a.zig $body
wfile $tmp/repo/src/b.zig $body
g init -q -b main
g -c user.name=t -c user.email=t@t add -A
g -c user.name=t -c user.email=t@t commit -qm base
proc branch {name file from to} {
    g checkout -q -b $name main
    set f [open $::tmp/repo/$file]; set s [read $f]; close $f
    wfile $::tmp/repo/$file [string map [list $from $to] $s]
    g -c user.name=t -c user.email=t@t commit -qam $name
}
# The first y() of the file is in one(), the z() after "fn three" in three().
branch a src/a.zig "fn two() void \{\n    x();\n    y();" "fn two() void \{\n    x();\n    ya();"
branch b src/a.zig "fn two() void \{\n    x();\n    y();" "fn two() void \{\n    x();\n    yb();"
branch c src/b.zig "fn one() void \{\n    x();\n    y();" "fn one() void \{\n    x();\n    yc();"
branch d src/a.zig "fn three() void \{\n    x();\n    y();" "fn three() void \{\n    x();\n    yd();"
g checkout -q main

set env(DEV_LANDER) $tmp/settings.tcl
wfile $tmp/settings.tcl "work [list $tmp/work]\n"
cd $tmp/repo
set dev [list sh $top/dev]

check footprint [string trim [exec {*}$dev sep -base main -refs {a c} -json]] \
    {{"min": 0.5, "footprints": {"a": ["src/a.zig:two"],"c": ["src/b.zig:one"]}, "pairs": [{"a": "a", "b": "c", "d": 1.00, "lost": false, "shared": []}], "order": ["a","c"]}}

# a and b: the same function, distance 0, a loss of separation, exit 1.
set rc [catch {exec {*}$dev sep -base main -refs {a b}} out]
check same-function-exit $rc 1
check same-function [lindex [split $out \n] 0] {sep: 0.00 a b (src/a.zig:two)}

# a and d: the same file, other functions: 1 - 0.25 = 0.75, no loss.
set rc [catch {exec {*}$dev sep -base main -refs {a d}} out]
check same-file-exit $rc 0
check same-file [string trim $out] {sep: 2 branches, 0 below 0.5}
set j [exec {*}$dev sep -base main -refs {a d} -json]
check same-file-d [regexp {"d": 0.75} $j] 1

# The order: c touches no other branch and goes first; a and b last.
check order [exec {*}$dev sep order -base main -refs {a b c}] "c\na\nb"

cd $top
file delete -force $tmp
if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
