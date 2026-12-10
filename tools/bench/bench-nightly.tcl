# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The nightly benchmarks of .github/workflows/bench-nightly.yml.
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-nightly.tcl run --ztcl PATH [--tclsh PATH] --out FILE
#   zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-nightly.tcl compare --dir DIR [--repo OWNER/NAME] --out FILE
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/bench/bench-nightly.tcl selftest
#
# The tool runs in tclsh 8.6 too, for the jobs of CI that have no ztcl.
#
# `run` measures each task and writes one TSV file for the night: lines
# of `# key value` (the commit, the date, the host), then one line
# `task<TAB>unit<TAB>value` for each task. The tasks:
#   - each script of bench/ that is no thread script: CPU ms of the
#     whole process, best of 5, with the default flags and `--no-jit`,
#     and the user instructions in millions when perf can count;
#   - each thread script: the ms of each line that it prints, best of 3;
#   - each script of bench/size/: wall ms, best of 3;
#   - the start: wall ms of `puts hi`, median of 21;
#   - the size of the `ztcl` program in bytes.
# With --tclsh, each script of bench/ also has a row for that tclsh: a
# reference for the reader, outside the rule below.
#
# `compare` reads the files of DIR, one for each night, in the order of
# their names, and writes the body of the issue of a regression to FILE:
# a task whose value is more than 15 % above the median of the 7 nights
# before the last two, on both of the last two nights. One slow night is
# noise and starts nothing. It prints the count of such tasks, and FILE
# is empty when the count is 0. It needs at least 9 nights.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source [file join $root tools lib measure.tcl]
# The rule of `compare`.
set limit 1.15
set base_nights 7

# The value of KEY in the dict D, or DEFAULT (dict getdef is Tcl 9).
proc getdef {d key default} {
    if {[dict exists $d $key]} {return [dict get $d $key]}
    return $default
}

proc die {msg} {
    puts stderr $msg
    exit 1
}

proc writefile {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

# The value of the option NAME in ARGS, or DEFAULT.
proc opt {args name {default ""}} {
    set i [lsearch -exact $args $name]
    if {$i < 0 || $i + 1 >= [llength $args]} {return $default}
    return [lindex $args $i+1]
}

proc git {args} {
    global root
    catch {exec git -C $root {*}$args 2>/dev/null} out
    return [string trim $out]
}

# Gives the number without trailing zeros as Python prints it: three
# decimals for a float, the integer for an integer.
proc num {v} {
    if {[string is integer -strict $v]} {return $v}
    return [format %.3f $v]
}

proc run {args} {
    global root
    set z [file normalize [opt $args --ztcl]]
    set tclsh [opt $args --tclsh]
    set rows {}
    set scripts {}
    foreach p [lsort [glob -directory $root/bench *.tcl]] {
        if {![string match thread_* [file tail $p]]} {lappend scripts $p}
    }
    foreach p $scripts {
        set name bench/[file tail $p]
        foreach {mode flags} {default {} no-jit --no-jit} {
            lappend rows [list "$name $mode" cpu_ms [measure::best 5 {measure::cpu_ms [list $z {*}$flags $p]}]]
            set n [measure::instructions [list $z {*}$flags $p]]
            if {$n ne ""} {lappend rows [list "$name $mode" minstr $n]}
        }
        if {$tclsh ne ""} {
            lappend rows [list "tclsh $name" cpu_ms [measure::best 5 {measure::cpu_ms [list $tclsh $p]}]]
        }
    }
    foreach p [lsort [glob -nocomplain -directory $root/bench thread_*.tcl]] {
        set best {}
        for {set i 0} {$i < 3} {incr i} {
            set text [measure::output [list $z --allow thread,event,package,clock $p]]
            foreach {- k v} [regexp -all -inline -line {^(\S+) ([0-9]+)} $text] {
                scan $v %d v
                if {![dict exists $best $k] || $v < [dict get $best $k]} {dict set best $k $v}
            }
        }
        dict for {line v} $best {lappend rows [list "bench/[file tail $p] $line" ms $v]}
    }
    foreach p [lsort [glob -nocomplain -directory $root/bench/size *.tcl]] {
        lappend rows [list bench/size/[file tail $p] wall_ms [measure::best 3 {measure::wall_ms [list $z $p]}]]
    }
    set hi [file join [pwd] .bench-hi-[pid].tcl]
    writefile $hi "puts hi\n"
    set times {}
    for {set i 0} {$i < 21} {incr i} {lappend times [measure::wall_ms [list $z $hi]]}
    file delete $hi
    lappend rows [list start wall_ms [measure::median $times]]
    lappend rows [list size bytes [file size $z]]
    catch {exec $z version} version
    set host "$::tcl_platform(machine) [exec nproc] CPUs"
    set text "# commit [git rev-parse HEAD]\n"
    append text "# date [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -timezone UTC]\n"
    append text "# host $host\n# version [string trim $version]\n"
    foreach r $rows {append text "[lindex $r 0]\t[lindex $r 1]\t[num [lindex $r 2]]\n"}
    writefile [opt $args --out] $text
    puts "[llength $rows] rows in [opt $args --out]"
}

# {head vals}: the head dict, and a dict of {task unit} to the number.
proc read_night {path} {
    set f [open $path]
    set data [read $f]
    close $f
    set head {}
    set vals {}
    foreach line [split $data \n] {
        if {[string match "# *" $line]} {
            set rest [string range $line 2 end]
            set i [string first " " $rest]
            if {$i < 0} {dict set head $rest ""} else {dict set head [string range $rest 0 $i-1] [string range $rest $i+1 end]}
        } elseif {$line ne ""} {
            lassign [split $line \t] task unit v
            dict set vals "$task\t$unit" $v
        }
    }
    return [list $head $vals]
}

# The rows that the rule finds in NIGHTS (a list of {head vals}), as
# {key med night1 night2}.
proc regressions {nights} {
    global limit base_nights
    set n [llength $nights]
    if {$n < $base_nights + 2} {return {}}
    set base [lrange $nights $n-[expr {$base_nights + 2}] $n-3]
    set last1 [lindex $nights end-1 1]
    set last2 [lindex $nights end 1]
    set out {}
    foreach key [lsort -ascii [dict keys $last2]] {
        set v2 [dict get $last2 $key]
        if {[string match "tclsh *" $key] || ![dict exists $last1 $key]} continue
        set old {}
        foreach b $base {
            if {[dict exists [lindex $b 1] $key]} {lappend old [dict get [lindex $b 1] $key]}
        }
        if {[llength $old] < $base_nights} continue
        set med [measure::median $old]
        set v1 [dict get $last1 $key]
        if {$med > 0 && $v1 > $med * $limit && $v2 > $med * $limit} {
            lappend out [list $key $med $v1 $v2]
        }
    }
    return $out
}

proc compare {args} {
    global limit base_nights
    set files [lsort -ascii [glob -nocomplain -directory [opt $args --dir] *.tsv]]
    set nights [lmap p $files {read_night $p}]
    set found [regressions $nights]
    set body {}
    if {[llength $found]} {
        set good [getdef [lindex $nights end-2 0] commit ""]
        set bad [getdef [lindex $nights end-1 0] commit ""]
        set span "[string range $good 0 7]..[string range $bad 0 7]"
        set repo [opt $args --repo]
        if {$repo ne "" && $good ne "" && $bad ne ""} {
            set span "\[$span\](https://github.com/$repo/compare/$good...$bad)"
        }
        set pct [expr {round(($limit - 1) * 100)}]
        lappend body "The nightly benchmarks of [file rootname [file tail [lindex $files end-1]]] and [file rootname [file tail [lindex $files end]]] are more than $pct % above the median of the $base_nights nights before, for these tasks:" "" \
            "| Task | Unit | Median | Night 1 | Night 2 | Slower |" "|---|---|---|---|---|---|"
        foreach f $found {
            lassign $f key med v1 v2
            lassign [split $key \t] task unit
            set slower [expr {round((min($v1, $v2) / $med - 1) * 100)}]
            lappend body "| `$task` | $unit | [format %.2f $med] | [format %.2f $v1] | [format %.2f $v2] | $slower % |"
        }
        lappend body "" "The first slow night came between the commits $span." "" \
            "The job of .github/workflows/bench-nightly.yml writes this issue, and closes it on the first night when the rule finds no task."
    }
    writefile [opt $args --out] [expr {[llength $body] ? "[join $body \n]\n" : ""}]
    puts [llength $found]
}

proc selftest {} {
    set k "bench/sum.tcl default\tcpu_ms"
    set t "tclsh bench/sum.tcl\tcpu_ms"
    proc night {day v} {
        upvar 1 k k t t
        return [list [dict create commit [format %040d $day]] [dict create $k $v $t $v]]
    }
    set steady {}
    for {set d 0} {$d < 7} {incr d} {lappend steady [night $d 100.0]}
    if {[regressions [concat $steady [list [night 7 130.0] [night 8 100.0]]]] ne ""} {error one-slow-night}
    if {[regressions [concat $steady [list [night 7 100.0] [night 8 130.0]]]] ne ""} {error last-slow-only}
    set found [regressions [concat $steady [list [night 7 120.0] [night 8 125.0]]]]
    if {[lmap f $found {lindex $f 0}] ne [list $k]} {error "found: $found"}
    if {[regressions [concat [lrange $steady 0 5] [list [night 7 120.0] [night 8 125.0]]]] ne ""} {error few-nights}
    puts "ok: the rule of compare"
}

switch -- [lindex $argv 0] {
    run {run {*}[lrange $argv 1 end]}
    compare {compare {*}[lrange $argv 1 end]}
    selftest {selftest}
    default {die "usage: bench-nightly.tcl run|compare|selftest"}
}
