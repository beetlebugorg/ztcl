# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Counts the user instructions, in millions, of ztcl with no JIT, of
# ztcl with both JIT tiers (the default of the `ztcl` program), and of tclsh.
#
#   ztcl --allow file,channels,exec --tclsh count.tcl ?options? FILE.tcl
#   ztcl --allow file,channels,exec --tclsh count.tcl ?options? -p PROC
#   ztcl --allow file,channels,exec --tclsh count.tcl ?options? -c 'COMMAND'
#
#   FILE.tcl       counts one script
#   -p PROC        counts one proc of micro.tcl
#   -c 'COMMAND'   counts a loop of 1,000,000 passes of one command. The
#                  loop has the variables a (hello), d ({a 1 b 2}),
#                  l ({1 2 3}), s, i.
#   --runner PATH  the runner (default zig-out/bin/ztcl)
#   --tclsh PATH   the tclsh (default tclsh)

set here [file dirname [file normalize [info script]]]
source [file join $here .. .. tools lib measure.tcl]
set runner [file join $here .. .. zig-out bin ztcl]
set tclsh tclsh
set mode file
set name ""
set args $argv
while {[llength $args]} {
    set a [lindex $args 0]
    set args [lrange $args 1 end]
    switch -- $a {
        --runner {set runner [lindex $args 0]; set args [lrange $args 1 end]}
        --tclsh {set tclsh [lindex $args 0]; set args [lrange $args 1 end]}
        -p - -c {set mode $a; set name [lindex $args 0]; set args [lrange $args 1 end]}
        default {set mode file; set name $a}
    }
}
if {$name eq ""} {
    puts stderr "usage: count.tcl ?--runner PATH? ?--tclsh PATH? FILE.tcl | -p PROC | -c 'COMMAND'"
    exit 2
}

set work [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] ztcl-count.[pid]]
file mkdir $work
set script [file join $work s.tcl]
switch -- $mode {
    -p {
        set in [open [file join $here micro.tcl]]
        set text [read $in]
        close $in
        regsub -all -line {^set PL .*} $text [string map {\\ \\\\ & \\&} "set PL {$name}"] text
    }
    -c {
        set text "proc f {n} {set a hello; set d {a 1 b 2}; set l {1 2 3}; set s 0; for {set i 0} {\$i<\$n} {incr i} {$name}; return \$s}\nf 1000000\n"
    }
    default {
        set in [open $name]
        set text [read $in]
        close $in
        set name [file tail $name]
    }
}
set out [open $script w]
puts -nonewline $out $text
close $out

proc count {args} {
    set v [measure::instructions $args]
    if {$v eq ""} {return ""}
    return [format %.1f $v]
}
puts [format {%-40s interp %8s  jit %8s  tclsh %8s} $name \
    [count $runner --allow clock --no-jit $script] \
    [count $runner --allow clock $script] \
    [count $tclsh $script]]
file delete -force $work
