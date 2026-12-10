# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Measures the numbers that the site, the README, and docs/performance.md
# quote, and prints them as Markdown tables.
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-site.tcl --ztcl PATH --tclsh [NAME=]PATH ... [--out FILE]
#
# Each --tclsh adds a column, such as --tclsh 8.6=PATH --tclsh 9.0=PATH
# --tclsh 9.1=PATH. With no NAME, the column has the version that the
# tclsh gives. With no --tclsh, it uses tclsh on the PATH. The columns
# go from the oldest release to the newest.
#
# The tables:
#   - The scripts of bench/ (not the thread scripts): CPU ms of the whole
#     process, best of 11 runs, for `--no-jit`, the default, and each tclsh.
#   - The same scripts: user instructions (`perf stat -e instructions:u`)
#     in millions for `--no-jit`, `--no-jit-tier2`, the default, and
#     each tclsh. The table is empty when perf has no hardware counter.
#   - `sum` of bench/sum.tcl with 10,000,000 passes: wall ms of the call
#     from `clock microseconds`, best of 5 runs.
#   - The thread scripts: the ms of each line that a script prints
#     (`name ms ...`), best of 5.
#   - The start: wall ms of `ztcl hi.tcl` for one `puts`, median of 50.
#   - The size of the `ztcl` program in bytes, and with gzip -9.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source [file join $root tools lib measure.tcl]

set z [file join $root zig-out bin ztcl]
set tclshs {}
set outfile ""
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        --ztcl {set z [lindex $argv [incr i]]}
        --tclsh {lappend tclshs [lindex $argv [incr i]]}
        --out {set outfile [lindex $argv [incr i]]}
        default {puts stderr "unknown argument $a"; exit 2}
    }
}
if {![llength $tclshs]} {set tclshs tclsh}
set ts [measure::tclsh_list $tclshs]
set heads [join [lmap t $ts {lindex $t 0}] " | "]
set dashes [string repeat "---|" [llength $ts]]
set out {}
set scripts {}
foreach p [lsort [glob -directory $root/bench *.tcl]] {
    if {![string match thread_* [file tail $p]]} {lappend scripts $p}
}

lappend out "## CPU ms, best of 11\n"
lappend out "| Script | `--no-jit` | default | $heads |"
lappend out "|---|---|---|$dashes"
foreach p $scripts {
    set cmds [list [list $z --no-jit $p] [list $z $p]]
    foreach t $ts {lappend cmds [list [lindex $t 1] $p]}
    set row {}
    foreach c $cmds {lappend row [measure::fmt [measure::best 11 {measure::cpu_ms $c}]]}
    lappend out "| `[file tail $p]` | [join $row { | }] |"
}

lappend out "\n## Instructions, millions\n"
lappend out "| Script | `--no-jit` | `--no-jit-tier2` | default | $heads |"
lappend out "|---|---|---|---|$dashes"
foreach p $scripts {
    set cmds [list [list $z --no-jit $p] [list $z --no-jit-tier2 $p] [list $z $p]]
    foreach t $ts {lappend cmds [list [lindex $t 1] $p]}
    set row {}
    foreach c $cmds {lappend row [measure::fmt [measure::instructions $c]]}
    lappend out "| `[file tail $p]` | [join $row { | }] |"
}

set work [file join [pwd] .bench-site-[pid]]
file mkdir $work
set loop [file join $work loop.tcl]
set f [open [file join $root bench sum.tcl]]
set body [string map [list {puts [sum 1000000]} {}] [read $f]]
close $f
set f [open $loop w]
puts -nonewline $f "${body}set t \[clock microseconds\]\nsum 10000000\nputs \"\[expr {(\[clock microseconds\] - \$t) / 1000.0}\] ms\"\n"
close $f
lappend out "\n## sum 10,000,000, wall ms of the call, best of 5\n"
lappend out "| Runner | ms |"
lappend out "|---|---|"
set rows [list [list "`--no-jit`" [list $z --no-jit --allow clock $loop]] \
    [list "`--no-jit-tier2`" [list $z --no-jit-tier2 --allow clock $loop]] \
    [list default [list $z --allow clock $loop]]]
foreach t $ts {lappend rows [list [lindex $t 0] [list [lindex $t 1] $loop]]}
foreach r $rows {
    lassign $r name c
    lappend out "| $name | [measure::fmt [measure::best 5 {measure::printed_ms $c}]] |"
}

lappend out "\n## Threads, ms that the script prints, best of 5\n"
lappend out "| Line | ztcl | $heads |"
lappend out "|---|---|$dashes"
foreach p [lsort [glob -nocomplain -directory $root/bench thread_*.tcl]] {
    set cmds [list [list $z --allow thread,event,package,clock $p]]
    foreach t $ts {lappend cmds [list [lindex $t 1] $p]}
    set best {}
    set lines {}
    set k 0
    foreach c $cmds {
        set b {}
        for {set i 0} {$i < 5} {incr i} {
            set text [measure::output $c]
            foreach {- name v} [regexp -all -inline -line {^(\S+) ([0-9]+)} $text] {
                scan $v %d v
                if {![dict exists $b $name] || $v < [dict get $b $name]} {dict set b $name $v}
            }
        }
        lappend best $b
    }
    dict for {name v} [lindex $best 0] {
        set others [lmap b [lrange $best 1 end] {dict getdef $b $name n/a}]
        lappend out "| `[file tail $p]` $name | $v | [join $others { | }] |"
    }
}

set hi [file join $work hi.tcl]
set f [open $hi w]
puts $f "puts hi"
close $f
proc startms {cmd} {
    set l {}
    for {set i 0} {$i < 50} {incr i} {lappend l [measure::wall_ms $cmd]}
    return [measure::median $l]
}
set start [startms [list $z $hi]]
set tstart [join [lmap t $ts {format "%s: %.2f ms" [lindex $t 0] [startms [list [lindex $t 1] $hi]]}] ", "]
set size [file size $z]
set gz [exec sh -c {gzip -9 -n -c "$1" | wc -c} sh $z]
lappend out "\n## Start and size\n"
lappend out "- `ztcl hi.tcl`, median of 50: [format %.2f $start] ms ($tstart)"
lappend out "- runner: [measure::fmt $size 0] bytes, gzip -9: [measure::fmt [string trim $gz] 0] bytes"
file delete -force $work

set text "[join $out \n]\n"
puts $text
if {$outfile ne ""} {
    set f [open $outfile w]
    puts -nonewline $f $text
    close $f
}
