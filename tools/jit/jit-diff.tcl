# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares the JIT with the interpreter on each test script.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-diff.tcl [--stress] [-t] [-r runner] [-x extra-flags] [script ...]
#
# For each script of tests/jit/, tests/mem/, and bench/, the tool runs
# the `ztcl` program with `--report --gc off` in three modes:
#
#   1. --no-jit (the reference)
#   2. --jit-threshold 0 --no-jit-tier2
#   3. --no-jit-tier2 (the default threshold)
#
# It compares stdout, stderr without the `jit` and `report` lines, the
# exit code, and the `compute` and `mem` fields of the report. When a
# script of tests/jit/ has a file `name.out`, the stdout and stderr of
# mode 1 must equal it. Each `.out` file comes from tclsh 8.6.16. A
# script with a line `# jit-diff-flags: ...` gets those flags in each
# mode. With `--gc on` in them, the tool compares only the output and the
# exit code: the time of a collection, and what the collector takes for an
# address, can change the counts. A script of tests/mem/ runs with
# `--tclsh` and a small pass count.
#
# It runs tests/jit/stack/ with --test-commands, with and without the
# JIT: the JIT must use no more native stack.
#
# Then it runs the compute limit sweep on each script of tests/jit/sweep/:
# for each compute limit from 0 to the full count of compute units of the script (at
# most 3000), modes 1 and 2 give the same output, exit code, compute units, and
# memory count.
#
# `-t` replaces `--no-jit-tier2` with `--jit-tier2-count 2` in each JIT mode.
#
# `--stress` runs modes 2 and 3 again with each stress mode of the JIT
# alone (`--jit-stress` 1, 2, 4, 8, 16) and all together (31). The
# environment variable JIT_STRESS_BITS adds more values. Mode 1
# also runs with the first failed allocation at 2, 3, and 5. The step
# limit sweep then also runs mode 2 with all stress modes.
#
# `-x` adds flags to each mode, for example `-x "--gc-stress 1"`: the
# memory count then differs, so the tool does not compare it.
# The environment variable JIT_DIFF_NO_OUT lists the names of scripts
# whose `.out` file is not compared, for a target that has no command
# of the script, such as `coroutine`. The modes are still compared.
# Run the tool under the memory cap of AGENTS.md. The exit code is 1
# when a script differs. A run has a time limit of 120 seconds.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set runner [file join $root zig-out bin ztcl]
set extra {}
set tier2 0
set stress 0
if {[lindex $argv 0] eq "--stress"} {
    set stress 1
    set argv [lrange $argv 1 end]
}
while {[string match -* [lindex $argv 0]]} {
    set argv [lassign $argv o]
    switch -- $o {
        -r {set argv [lassign $argv runner]}
        -x {set argv [lassign $argv extra]; set extra [run::words $extra]}
        -t {set tier2 1}
        default {exit 2}
    }
}
set only $argv
if {$tier2} {set t2 {--jit-tier2-count 2}} else {set t2 {--no-jit-tier2}}
set modes [list {--no-jit} [concat {--jit-threshold 0} $t2] $t2]
set sweepMode [lindex $modes 1]
proc envList {name} {
    if {[info exists ::env($name)]} {return [run::words $::env($name)]}
    return {}
}
if {$stress} {
    set jitModes {}
    # JIT_STRESS_BITS adds stress values, for example "32 63" for the
    # guard schedule of tier 2 when the `ztcl` program has it.
    foreach n [concat 1 2 4 8 16 31 [envList JIT_STRESS_BITS]] {
        foreach m [lrange $modes 1 end] {lappend jitModes [concat $m --jit-stress $n]}
    }
    foreach k {2 3 5} {
        lappend jitModes [concat [lindex $modes 1] --jit-stress 1 --jit-stress-alloc $k]
    }
    set modes [concat [list [lindex $modes 0]] $jitModes]
    set sweepMode [concat {--jit-threshold 0} $t2 {--jit-stress 31}]
}
# No clock: a time from `time` or `clock` differs from run to run. The
# event loop stays on: the scripts of tests/jit/ with `after` and `vwait`
# need it, and their output depends only on the script.
set base [concat {--report --gc off --compute 1000000000 --deny clock} $extra]
set compareMem [expr {[llength $extra] == 0}]

proc scripts {} {
    set out {}
    foreach d {tests/jit tests/mem bench} {
        foreach f [lsort [glob -tails -directory [file join $::root $d] *.tcl]] {lappend out $d/$f}
    }
    return $out
}

# The flags of a script. The `.out` files come from tclsh 8.6.16, so a
# script follows 8.6 unless its flags name a release.
proc flagsOf {path} {
    set flags {}
    foreach line [split [run::read [file join $::root $path]] \n] {
        if {[regexp {^# jit-diff-flags: (.*)} $line - m]} {
            set flags [run::words $m]
            break
        }
    }
    if {"--tcl" in $flags} {return $flags}
    return [concat {--tcl 8.6} $flags]
}

# Runs a script in a mode. It gives a dict of stdout, stderr (the lines
# that remain), code, compute, and mem.
proc runOne {path mode {limit {}}} {
    set flags [flagsOf $path]
    set args [concat $::runner $::base $flags $mode]
    if {$limit ne ""} {
        set args [lreplace $args [expr {[lsearch $args --compute] + 1}] [expr {[lsearch $args --compute] + 1}] $limit]
    }
    if {[string match tests/mem/* $path]} {
        lappend args --tclsh $path [expr {[string first b64 $path] >= 0 ? "30" : "2000"}]
    } else {
        lappend args $path
    }
    set r [run::split -cwd $::root {*}$args]
    set err [split [encoding convertfrom utf-8 [dict get $r err]] \n]
    # A text that ends with a newline has no last empty line.
    if {[lindex $err end] eq ""} {set err [lrange $err 0 end-1]}
    set rep {}
    set rest {}
    foreach l $err {
        if {[string match "report *" $l]} {
            lappend rep $l
        } elseif {![string match "jit *" $l] && ![string match "gc collections*" $l]} {
            lappend rest $l
        }
    }
    set fields [dict create]
    if {[llength $rep]} {
        foreach kv [lrange [lindex $rep end] 1 end] {
            lassign [split $kv =] k v
            dict set fields $k $v
        }
    }
    set key [dict create stdout [dict get $r out] stderr $rest code [dict get $r code]]
    if {[string match "*--gc on*" $flags]} {return $key}
    dict set key compute [expr {[dict exists $fields compute] ? [dict get $fields compute] : ""}]
    if {$::compareMem} {
        dict set key mem [expr {[dict exists $fields mem] ? [dict get $fields mem] : ""}]
    }
    return $key
}

proc show {v} {
    if {[string length $v] > 300} {set v [string range $v 0 299]}
    return $v
}

set bad 0
set count 0
set noOut [envList JIT_DIFF_NO_OUT]
foreach path [expr {[llength $only] ? $only : [scripts]}] {
    set ref [runOne $path [lindex $modes 0]]
    set exp [file join $root [string range $path 0 end-4].out]
    if {[string match tests/jit/* $path] && [file exists $exp] && [llength $extra] == 0 && [file tail $path] ni $noOut} {
        set want [run::readBinary $exp]
        set got [dict get $ref stdout]
        foreach l [dict get $ref stderr] {append got [encoding convertto utf-8 $l]\n}
        if {$got ne $want} {
            puts "DIFF $path: the interpreter differs from tclsh"
            # The first line that differs shows the cause in a CI log.
            set gl [split $got \n]
            set wl [split $want \n]
            for {set i 0} {$i < max([llength $gl], [llength $wl])} {incr i} {
                if {[lindex $gl $i] ne [lindex $wl $i]} {
                    puts "  line [expr {$i + 1}] got:  [show [lindex $gl $i]]"
                    puts "  line [expr {$i + 1}] want: [show [lindex $wl $i]]"
                    break
                }
            }
            incr bad
        }
    }
    foreach m [lrange $modes 1 end] {
        set got [runOne $path $m]
        incr count
        if {$got ne $ref} {
            puts "DIFF $path [join $m " "]"
            dict for {k v} $ref {
                if {$v ne [dict get $got $k]} {
                    puts "  $k: [show $v] != [show [dict get $got $k]]"
                }
            }
            incr bad
        }
    }
}
puts "scripts: $count runs compared, $bad differ"

set sweeps 0
if {[llength $only] == 0} {
    foreach f [lsort [glob -tails -directory [file join $root tests jit sweep] *.tcl]] {
        set path tests/jit/sweep/$f
        set full [dict get [runOne $path [lindex $modes 0]] compute]
        for {set limit 0} {$limit <= min($full, 3000)} {incr limit} {
            set a [runOne $path [lindex $modes 0] $limit]
            set b [runOne $path $sweepMode $limit]
            incr sweeps
            if {$a ne $b} {
                puts "DIFF $path at compute limit $limit"
                dict for {k v} $a {
                    if {$v ne [dict get $b $k]} {puts "  $k: [show $v] != [show [dict get $b $k]]"}
                }
                incr bad
                break
            }
        }
    }
    puts "sweep: $sweeps compute limits compared"
}
# The native stack of one proc call level: the JIT uses no more.
if {[llength $only] == 0} {
    set path tests/jit/stack/depth.tcl
    set got {}
    foreach m {{--no-jit} {--jit-threshold 0 --no-jit-tier2}} {
        set r [run::split -cwd $root $runner --test-commands {*}$m $path]
        set w [string trim [dict get $r out]]
        lappend got [expr {[dict get $r code] == 0 && $w ne "" ? [lindex $w end] : -1}]
    }
    lassign $got g0 g1
    set ok [expr {$g0 > 0 && $g1 > 0 && $g1 <= $g0}]
    puts "native stack of 500 calls: $g0 bytes without the JIT, $g1 with it: [expr {$ok ? "ok" : "FAIL"}]"
    if {!$ok} {incr bad}
}
puts "total: $bad differ"
run::cleanup
exit [expr {$bad != 0}]
