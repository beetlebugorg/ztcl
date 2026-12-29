# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of tools/dev/land/parts.tcl: dev::land::failLines and
# dev::land::newFails, the failure lines of a check and the ones that a
# branch adds to a check that fails on main too; and the repair of a Zig
# cache (#2376), its prune, and the delete of an old h/.
#
# - A check with FAIL lines gives those lines.
# - A check with no FAIL line, such as file-size, gives the lines of its
#   log, so a branch that makes the failure worse adds a line, and a
#   branch with the same failure adds none. A hash in a cache path does
#   not count, nor a time, a size of memory, or a folder named by
#   numbers, nor the summary lines of a test run.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/land-fails.tcl
# (prune runs du).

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

# The check of main after the lands: a check that failed at FROM too
# excuses only its old cases. A suite check is one check for many files,
# and a new file below its floor is a new break.
set suiteMain "##dev case lindex.test ok {pass 90}\n##dev case eval.test fail {pass 30, recorded 31}\n##dev case regexp.test ok {pass 252}\n"
set m [tree [file join $tmp m5] suite-9.1 $suiteMain]
dev::write [file join $dir main-abc.suite-9.1.fail] [join [dev::land::failLines $m suite-9.1] \n]\n
set same [tree [file join $tmp b5] suite-9.1 $suiteMain]
set drop [tree [file join $tmp b6] suite-9.1 [string map {"regexp.test ok {pass 252}" "regexp.test fail {pass 251, recorded 252}"} $suiteMain]]
check "sameFails: the same file below its floor is old" [dev::land::sameFails $dir abc $same suite-9.1] suite-9.1
check "sameFails: one more file below its floor is new" [dev::land::sameFails $dir abc $drop suite-9.1] {}
check "sameFails: a check with no lines of main is old" [dev::land::sameFails $dir abc $drop wasm-point] wasm-point

# A Zig cache with a manifest of an output that went (#2376): the step
# fails while h/ has the manifest, and the lander empties h/ once and
# runs it again. A step that fails for another reason runs once. The
# stream here is a stand-in: it fails while the manifest is there.
set zc [file join $tmp zc]
file mkdir [file join $zc h]
dev::write [file join $zc h stale.txt] "0 1 2 abc options.zig\n"
set saidEnv [expr {[info exists env(ZIG_LOCAL_CACHE_DIR)] ? $env(ZIG_LOCAL_CACHE_DIR) : ""}]
unset -nocomplain env(ZIG_LOCAL_CACHE_DIR)
set runs {}
proc dev::land::stream {dir command} {
    lappend ::runs $command
    if {$command eq "real"} {return [list 1 {{error: expected type bool, found u8}}]}
    if {[file exists [file join $::zc h stale.txt]]} {return [list 1 {{error: unable to load options.zig: FileNotFound}}]}
    list 0 {{ok}}
}
check "cache: the step passes on the second run" [lindex [dev::land::streamCached $tmp $zc build] 0] 0
check "cache: the other failure stays" [lindex [dev::land::streamCached $tmp $zc real] 0] 1
check "cache: two runs of the step with the fault, one of the other" $runs {build build real}
check "cache: the manifests are gone, h/ stays" [list [glob -nocomplain -directory [file join $zc h] *] [file isdirectory [file join $zc h]]] {{} 1}
set other [file join $tmp zc2]
file mkdir [file join $other h]
dev::write [file join $other h stale.txt] x
dev::write [file join $zc h stale.txt] x
set env(ZIG_LOCAL_CACHE_DIR) $other
dev::land::streamCached $tmp $zc again
check "cache: the cache of ZIG_LOCAL_CACHE_DIR, when it is set" [list [llength [glob -nocomplain -directory [file join $other h] *]] [llength [glob -nocomplain -directory [file join $zc h] *]]] {0 1}
if {$saidEnv eq ""} {unset env(ZIG_LOCAL_CACHE_DIR)} else {set env(ZIG_LOCAL_CACHE_DIR) $saidEnv}
check "cacheFault: the forms of the fault" [lmap t {
    "error: unable to load options.zig: FileNotFound"
    "error: FileNotFound: CACHE/o/0123456789abcdef0123456789abcdef/options.zig"
    "error: checking cache failed: FileNotFound"
    "error: expected type bool, found u8"
} {expr {[dev::land::cacheFault $t] ne ""}}] {1 1 1 0}

# A prune deletes the oldest outputs and all of the manifests, and when
# it stops on the way it leaves no manifest: h/ goes before o/.
set zp [file join $tmp zp]
foreach {d age} {a 300 b 200 c 100} {
    file mkdir [file join $zp o $d]
    dev::write [file join $zp o $d big] [string repeat x 400000]
    file mtime [file join $zp o $d] [expr {[clock seconds] - $age}]
}
file mkdir [file join $zp h]
dev::write [file join $zp h m.txt] manifest
rename file dev::land::realFile
proc file {args} {
    if {[lindex $args 0] eq "delete" && [string match */o/* [lindex $args end]]} {
        set ::hAtDelete [glob -nocomplain -directory [file join $::zp h] *]
    }
    dev::land::realFile {*}$args
}
set hAtDelete none
dev::land::prune $zp 0
rename file {}
rename dev::land::realFile file
check "prune: no manifest while an output goes" $hAtDelete {}
check "prune: the oldest outputs go, h/ stays and is empty" [list [lmap d [glob -nocomplain -directory [file join $zp o] *] {file tail $d}] [glob -nocomplain -directory [file join $zp h] *] [file isdirectory [file join $zp h]]] {c {} 1}

# An emptying of h/ that stopped between its rename and its delete left
# h.old-PID of a process that is gone. The next emptying deletes it.
# alive is in land.tcl, which this test does not load: here a process
# with another number than this one is gone.
proc dev::land::alive {pid} {expr {$pid == [pid]}}
set gone 999999
file mkdir [file join $zp h.old-$gone x]
dev::land::emptyManifests $zp
check "emptyManifests: the old h/ of one that stopped goes" [glob -nocomplain -tails -directory $zp h.old-*] {}

file delete -force $tmp
if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
