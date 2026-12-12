# Runs the scripts of bench/ on ztcl and on one or more reference
# tclsh, and prints a Markdown table of the times. The thread scripts
# are left out: tools/bench/bench-site.tcl runs them with the capabilities
# that they need.
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl ?--ztcl PATH? ?--ztcl-arg ARG ...? ?--tclsh ?NAME=?PATH ...? ?--runs N? ?SCRIPT ...?
#
# Each time is the best wall time of N runs of the whole process, in
# milliseconds, so run it on a quiet machine. Each --tclsh adds a
# column, such as --tclsh 8.6=PATH --tclsh 9.1=PATH. With no NAME, the
# column has the version that the tclsh gives. With no --tclsh, it
# uses tclsh on the PATH. The columns go from the oldest release to
# the newest. Each --ztcl-arg passes one word to ztcl, such as --jit.
#
# A time counts only when the outputs are the same (#1631): the stdout
# of ztcl must equal the stdout of the tclsh, byte for byte. A tclsh
# with another output gets "differs" in place of its time, and ztcl
# gets "differs" when its output equals no tclsh. A script that exits
# with an error gets "failed". The exit code is 1 when any cell is not
# a time.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]

proc usage {} {
    puts stderr "usage: ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl ?--ztcl PATH? ?--ztcl-arg ARG ...? ?--tclsh ?NAME=?PATH ...? ?--runs N? ?SCRIPT ...?"
    exit 2
}

# The stdout of one run of `cmd`, and its wall time in milliseconds,
# or the word failed with the message.
proc run {cmd} {
    set t0 [clock microseconds]
    if {[catch {exec {*}$cmd 2>@1} out]} {
        return [list failed $out]
    }
    return [list [expr {([clock microseconds] - $t0) / 1000.0}] $out]
}

# The best time of `runs` runs, and the output of the first run. A run
# with another output than the first counts as failed: a benchmark
# must give the same output each time.
proc best {cmd runs} {
    lassign [run $cmd] best out
    if {$best eq "failed"} { return [list failed $out] }
    for {set i 1} {$i < $runs} {incr i} {
        lassign [run $cmd] t o
        if {$t eq "failed" || $o ne $out} { return [list failed $o] }
        if {$t < $best} { set best $t }
    }
    return [list $best $out]
}

# A path with a slash as a full path: exec runs only a full path or a
# bare name, which it finds in PATH.
proc fullPath {p} {
    if {[string first / $p] >= 0} { return [file normalize $p] }
    return $p
}

# (label, path) of each --tclsh word NAME=PATH or PATH, the oldest
# release first.
proc tclshList {words} {
    set out {}
    foreach w $words {
        set name ""
        set path $w
        if {[string first = $w] >= 0 && ![file exists $w]} {
            set i [string first = $w]
            set name [string range $w 0 $i-1]
            set path [string range $w $i+1 end]
        }
        set path [fullPath $path]
        set level [string trim [exec $path << "puts \[info patchlevel\]\n"]]
        set key {}
        foreach n [regexp -all -inline {[0-9]+} $level] { lappend key [format %06d $n] }
        lappend out [list [join $key .] "tclsh [expr {$name eq {} ? $level : $name}]" $path]
    }
    set res {}
    foreach e [lsort -index 0 $out] { lappend res [lrange $e 1 2] }
    return $res
}

set ztcl [file join $root zig-out bin ztcl]
set zargs {}
set tclshs {}
set runs 5
set scripts {}
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        --ztcl { set ztcl [fullPath [lindex $argv [incr i]]] }
        --ztcl-arg { lappend zargs [lindex $argv [incr i]] }
        --tclsh { lappend tclshs [lindex $argv [incr i]] }
        --runs { set runs [lindex $argv [incr i]] }
        -h - --help { usage }
        default {
            if {[string match -* $a]} { usage }
            lappend scripts $a
        }
    }
}
if {$i > [llength $argv] || ![string is integer -strict $runs] || $runs < 1} { usage }
if {![llength $tclshs]} { set tclshs [list tclsh] }
if {![llength $scripts]} {
    foreach path [lsort [glob -directory [file join $root bench] *.tcl]] {
        if {![string match thread_* [file tail $path]]} { lappend scripts $path }
    }
}
set ts [tclshList $tclshs]

set head "| Benchmark | ztcl (ms) |"
set rule "|---|---|"
foreach t $ts {
    append head " [lindex $t 0] (ms) |"
    append rule "---|"
}
puts $head
puts $rule
set bad 0
foreach path $scripts {
    # The capabilities that the script asks for in its lines
    # "#: allow NAME ...", for ztcl; tclsh reads them as comments.
    set allow {}
    set f [open $path]
    foreach line [split [read $f] \n] {
        if {[regexp {^#: allow (.*)$} $line -> names]} { lappend allow {*}$names }
    }
    close $f
    set cap [expr {[llength $allow] ? [list --allow [join $allow ,]] : {}}]
    lassign [best [list $ztcl {*}$zargs {*}$cap $path] $runs] z zout
    set cells {}
    set same 0
    foreach t $ts {
        lassign [best [list [lindex $t 1] $path] $runs] v out
        if {$v eq "failed"} {
            lappend cells failed
            incr bad
        } elseif {$z eq "failed" || $out ne $zout} {
            lappend cells differs
            incr bad
        } else {
            lappend cells [format %.1f $v]
            incr same
        }
    }
    if {$z eq "failed"} {
        set zc failed
        incr bad
    } elseif {!$same} {
        set zc differs
        incr bad
    } else {
        set zc [format %.1f $z]
    }
    puts "| `[file tail $path]` | $zc | [join $cells { | }] |"
}
exit [expr {$bad ? 1 : 0}]
