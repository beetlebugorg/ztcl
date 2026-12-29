# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the standard files of the program ztcl when they are files
# that another program shares, as in tclsh:
#
# - with standard output and standard error in one file, as with
#   `ztcl s.tcl > log 2>&1`, no text of one overwrites text of the other;
# - a program that starts with an open file as standard input reads on
#   where the one before it stopped.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/std-files.tcl ztcl
# It needs sh.

set ztcl [file normalize [lindex $argv 0]]
set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join $top .zig-cache std-files-[pid]]
file mkdir $tmp
set fails 0

proc put {name text} {
    set f [open [file join $::tmp $name] w]
    puts -nonewline $f $text
    close $f
}
proc expect {what got want} {
    if {$got ne $want} {
        puts "FAIL $what\n  got:  $got\n  want: $want"
        incr ::fails
    }
}
# Runs the line LINE of sh in the folder, with the program as $1, and
# gives the text of the file `log`.
proc log {line} {
    exec sh -c "cd \"\$2\" && $line" sh $::ztcl $::tmp
    set f [open [file join $::tmp log]]
    set text [read $f]
    close $f
    return $text
}

put both.tcl {puts stderr e1; puts o1; puts stderr e2; puts o2}
set both [lsort [split [string trim [log {"$1" both.tcl > log 2>&1}]] \n]]
expect "both in one file" $both {e1 e2 o1 o2}
put log "old\n"
set both [lsort [split [string trim [log {"$1" both.tcl >> log 2>&1}]] \n]]
expect "both at the end of a file" $both {e1 e2 o1 o2 old}

put in "skipped\nputs run\n"
expect "the rest of standard input" \
    [string map {"% " {}} [string trim [log {{ read x; "$1"; } < in > log}] "% \n"]] run

file delete -force $tmp
if {$fails} {
    puts "$fails failed"
    exit 1
}
puts "std-files: all passed"
