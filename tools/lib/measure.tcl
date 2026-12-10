# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the benchmark tools: the CPU time, the wall time, and
# the user instructions of a command, and a number with groups of three
# digits. Load it with `source`. The tools need the capabilities file,
# channels, exec, and clock.

namespace eval measure {}

# The CPU ms (user and system) of one run of CMD, with its output
# dropped. The `time` of bash gives the times of the child.
proc measure::cpu_ms {cmd} {
    set out [exec bash -c {TIMEFORMAT="%3U %3S"; { time "$@" >/dev/null 2>&1; } 2>&1; exit 0} bash {*}$cmd]
    lassign [lrange [split [string trim [lindex [split $out \n] end]]] 0 1] u s
    return [expr {1000.0 * ($u + $s)}]
}

# The wall ms of one run of CMD, with its output dropped.
proc measure::wall_ms {cmd} {
    set t [clock microseconds]
    catch {exec {*}$cmd >/dev/null 2>/dev/null}
    return [expr {([clock microseconds] - $t) / 1000.0}]
}

# The user instructions of CMD in millions, or "" when perf cannot count.
proc measure::instructions {cmd} {
    if {[auto_execok perf] eq ""} {return ""}
    set tmp [file tempfile name .perf]
    close $tmp
    catch {exec perf stat -x, -e instructions:u -o $name -- {*}$cmd >/dev/null 2>/dev/null}
    set f [open $name]
    set data [read $f]
    close $f
    file delete $name
    foreach line [split $data \n] {
        set parts [split $line ,]
        if {[llength $parts] > 2 && [string first instructions [lindex $parts 2]] >= 0 && [string is digit -strict [string trim [lindex $parts 0]]]} {
            return [expr {[string trim [lindex $parts 0]] / 1e6}]
        }
    }
    return ""
}

# The standard output of CMD, or what it gave before an error.
proc measure::output {cmd} {
    catch {exec {*}$cmd 2>/dev/null} out
    return $out
}

# The last number before "ms" in the output of CMD, or "".
proc measure::printed_ms {cmd} {
    set nums [regexp -all -inline {([0-9]+(?:\.[0-9]+)?)\s*ms} [output $cmd]]
    if {![llength $nums]} {return ""}
    return [lindex $nums end]
}

# The median of a list of numbers, as the Python statistics module gives it.
proc measure::median {vals} {
    set v [lsort -real $vals]
    set n [llength $v]
    if {$n % 2} {return [lindex $v [expr {$n / 2}]]}
    return [expr {([lindex $v [expr {$n / 2 - 1}]] + [lindex $v [expr {$n / 2}]]) / 2.0}]
}

# The smallest of the numbers that a script of N runs gives.
proc measure::best {n script} {
    set best ""
    for {set i 0} {$i < $n} {incr i} {
        set v [uplevel 1 $script]
        if {$v ne "" && ($best eq "" || $v < $best)} {set best $v}
    }
    return $best
}

# A number with DIGITS decimals and a comma between the groups of three
# digits, or n/a for an empty value.
proc measure::fmt {v {digits 1}} {
    if {$v eq ""} {return n/a}
    set s [format %.${digits}f $v]
    lassign [split $s .] int frac
    set sign ""
    if {[string index $int 0] eq "-"} {set sign -; set int [string range $int 1 end]}
    while {[regsub {^(\d+)(\d{3})} $int {\1,\2} int]} {}
    if {$frac ne ""} {append int .$frac}
    return $sign$int
}

# The (label, path) pairs for the words NAME=PATH or PATH, the oldest
# release first. The label is "tclsh NAME", and NAME is the version that
# the tclsh gives when the word has none.
proc measure::tclsh_list {words} {
    set rows {}
    foreach w $words {
        set name ""
        set path $w
        if {[string first = $w] >= 0 && ![file exists $w]} {
            set i [string first = $w]
            set name [string range $w 0 $i-1]
            set path [string range $w $i+1 end]
        }
        set level [string trim [exec $path << "puts \[info patchlevel\]\n"]]
        if {$level eq ""} {
            puts stderr "$path gives no version"
            exit 1
        }
        lappend rows [list [lmap x [regexp -all -inline {[0-9]+} $level] {scan $x %d}] "tclsh [expr {$name ne "" ? $name : $level}]" $path]
    }
    set out {}
    foreach r [lsort -command {apply {{a b} {
        foreach x [lindex $a 0] y [lindex $b 0] {
            if {$x eq ""} {return -1}
            if {$y eq ""} {return 1}
            if {$x != $y} {return [expr {$x < $y ? -1 : 1}]}
        }
        return 0
    }}} $rows] {
        lappend out [list [lindex $r 1] [lindex $r 2]]
    }
    return $out
}
