# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of dev::land::failLines and dev::land::newFails
# (tools/dev/land/parts.tcl): the failure lines of a check, and the ones
# that a branch adds to a check that fails on main too.
#
# - A check with FAIL lines gives those lines.
# - A check with no FAIL line, such as file-size, gives the lines of its
#   log, so a branch that makes the failure worse adds a line, and a
#   branch with the same failure adds none. A hash in a cache path does
#   not count, nor a time, a size of memory, or a folder named by
#   numbers, nor the summary lines of a test run.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/land-fails.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev::land {}
source [file join $top tools dev lib base.tcl]
source [file join $top tools dev land parts.tcl]

set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] land-fails-[expr {int(rand()*1e9)}]]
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

# A worktree with one run of the check `name` that printed `text`.
proc tree {dir name text} {
    file mkdir [file join $dir .dev runs 1]
    dev::write [file join $dir .dev runs 1 $name.log] $text
    return $dir
}

set big "file-size: src/tests.zig has 7643 lines, more than 7607: split it by concern\n"
set bigger "file-size: src/audio/cmd.zig has 2295 lines, more than 2226: split it by concern\n$big"

set main [tree [file join $tmp main] file-size $big]
check "no FAIL line: the lines of the log" [dev::land::failLines $main file-size] [list [string trim $big]]
check "FAIL lines only" \
    [dev::land::failLines [tree [file join $tmp f] api-fuzz "ok   one\nFAIL new: two\nnote\n"] api-fuzz] {{FAIL new: two}}
check "ok lines are no failure" \
    [dev::land::failLines [tree [file join $tmp o] x "ok   one\n"] x] {}

set dir [file join $tmp dir]
file mkdir $dir
dev::write [file join $dir main-abc.file-size.fail] [join [dev::land::failLines $main file-size] \n]\n
check "same failure as main: nothing new" \
    [dev::land::newFails $dir abc [tree [file join $tmp same] file-size $big] file-size] {}
check "a file more over its limit: new" \
    [dev::land::newFails $dir abc [tree [file join $tmp worse] file-size $bigger] file-size] \
    [list [lindex [split $bigger \n] 0]]

set cmd "error: failed command: wasm-tools component new ./.zig-cache/o/%s/ztcl.embed.wasm\n"
set m [tree [file join $tmp m2] wasi [format $cmd 0c4fcc21942a9e7f1b6f1c1703e4b8dc]]
dev::write [file join $dir main-abc.wasi.fail] [join [dev::land::failLines $m wasi] \n]\n
check "a hash of a cache path: nothing new" \
    [dev::land::newFails $dir abc [tree [file join $tmp b2] wasi [format $cmd 9f1e2d3c4b5a69788796a5b4c3d2e1f0]] wasi] {}

set unit "error: 'wasmrt.tests.test.memory' failed:\n+- run test 10 pass (10 total) %s MaxRSS:%s\nBuild Summary: 3/4 steps succeeded\n"
set m [tree [file join $tmp m3] unit [format $unit 798ms 14M]]
dev::write [file join $dir main-abc.unit.fail] [join [dev::land::failLines $m unit] \n]\n
check "a time and a size of memory: nothing new" \
    [dev::land::newFails $dir abc [tree [file join $tmp b3] unit [format $unit 1.2s 15M]] unit] {}
check "the summary of a test run is no failure line" \
    [dev::land::failLines $m unit] [list "error: 'wasmrt.tests.test.memory' failed:"]

set ex "FAIL docs/reference/x.tcl: 0 of 4 examples ran: WT/zig-out/refdoc-run/%s/examples.tcl:11: no\n"
set m [tree [file join $tmp m4] doc [format $ex 9032-2]]
dev::write [file join $dir main-abc.doc.fail] [join [dev::land::failLines $m doc] \n]\n
check "a folder named by numbers: nothing new" \
    [dev::land::newFails $dir abc [tree [file join $tmp b4] doc [format $ex 1538-7]] doc] {}

file delete -force $tmp
if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
