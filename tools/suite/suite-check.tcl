# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares the pass counts of a full suite run with docs/dev/suite-counts.tsv.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/suite/suite-check.tcl files.tsv files-jit.tsv ?counts.tsv?
#
# The two files are logs of `./dev suite run -all -out` with the suite runner,
# without and with -j. The pass count of each file must be at least the
# count in docs/dev/suite-counts.tsv, or in counts.tsv when it is given.
# The timing tests of socket.test, io.test, and chanio.test change
# between runs, so their counts can be lower by 2. Prints a Markdown
# table of the counts and exits with status 1 when a count dropped.

namespace eval suitecheck {
    variable here [file dirname [file dirname [file normalize [info script]]]]
    variable LOOSE {socket.test 2 io.test 2 chanio.test 2}
}

proc suitecheck::lines {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    set out [split [string map [list \r\n \n] $text] \n]
    # The text after the last newline is a line only when it has text.
    if {[lindex $out end] eq ""} { set out [lrange $out 0 end-1] }
    return $out
}

# The pass count of each file of a log: a line of 5 columns has the name
# and the count first.
proc suitecheck::load {path} {
    set runs {}
    foreach line [lines $path] {
        set c [split $line \t]
        if {[llength $c] == 5} { dict set runs [lindex $c 0] [expr {int([lindex $c 1])}] }
    }
    return $runs
}

# A number with a comma between each group of 3 digits, and with a sign
# when `sign` is true.
proc suitecheck::commas {n {sign 0}} {
    set digits [expr {abs($n)}]
    while {[regsub {^(\d+)(\d{3})} $digits {\1,\2} digits]} {}
    if {$n < 0} { return "-$digits" }
    if {$sign} { return "+$digits" }
    return $digits
}

proc suitecheck::main {argv} {
    variable here
    variable LOOSE
    if {[llength $argv] < 2 || [llength $argv] > 3} {
        puts "usage: ztcl --allow file,channels --tclsh tools/suite/suite-check.tcl files.tsv files-jit.tsv ?counts.tsv?"
        return 2
    }
    # A third argument is another file of counts, such as the counts of Tcl 9.1.
    set counts [expr {[llength $argv] > 2 ? [lindex $argv 2] : [file join $here .. docs dev suite-counts.tsv]}]
    set base {}
    foreach line [lines $counts] {
        if {[string index $line 0] eq "#" || [string trim $line] eq ""} continue
        lassign [split $line \t] name p jp
        dict set base $name [list [expr {int($p)}] [expr {int($jp)}]]
    }
    set runs [list [load [lindex $argv 0]] [load [lindex $argv 1]]]
    set drops {}
    puts "| Run | Pass | Recorded | Change |"
    puts "|---|---|---|---|"
    set i 0
    foreach label {interpreter JIT} {
        set run [lindex $runs $i]
        set total 0
        dict for {name pass} $run { incr total $pass }
        set want [lindex [dict get $base total] $i]
        puts "| $label | [commas $total] | [commas $want] | [commas [expr {$total - $want}] 1] |"
        foreach name [lsort [dict keys $base]] {
            if {$name eq "total"} continue
            set recorded [lindex [dict get $base $name] $i]
            set got [expr {[dict exists $run $name] ? [dict get $run $name] : 0}]
            set loose [expr {[dict exists $LOOSE $name] ? [dict get $LOOSE $name] : 0}]
            if {$got < $recorded - $loose} { lappend drops "$label: $name pass $got, recorded $recorded" }
        }
        incr i
    }
    foreach d $drops { puts "- $d" }
    return [expr {[llength $drops] ? 1 : 0}]
}

exit [suitecheck::main $argv]
