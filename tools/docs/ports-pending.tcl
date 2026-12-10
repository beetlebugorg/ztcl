# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the entries of the command reference with no port (ztcl#2049).
# tools/docs/ports.tcl writes OUT/skips.tsv: each entry that it cannot
# port, and the reason. Each such entry must be in
# tools/docs/ports-pending.tsv, the list of the entries that wait for a
# port, and each entry of that list must still have no port. So a new
# command with no port fails the check, and a port that a change adds
# must take its entry out of the list.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/ports-pending.tcl OUT

proc rows {path} {
    set f [open $path]
    fconfigure $f -encoding utf-8
    set rows {}
    foreach line [split [read $f] \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        lassign [split $line \t] name reason
        dict set rows $name $reason
    }
    close $f
    return $rows
}

if {[llength $argv] != 1} {
    puts stderr "usage: ports-pending.tcl OUT"
    exit 2
}
set skips [rows [file join [lindex $argv 0] skips.tsv]]
set pending [rows [file join [file dirname [info script]] ports-pending.tsv]]
set faults 0
foreach name [lsort [dict keys $skips]] {
    if {![dict exists $pending $name]} {
        puts "error: missing port: $name ([dict get $skips $name]): write its port, or add it to tools/docs/ports-pending.tsv with an issue"
        incr faults
    }
}
foreach name [lsort [dict keys $pending]] {
    if {![dict exists $skips $name]} {
        puts "error: $name has a port now, or no entry: take it out of tools/docs/ports-pending.tsv"
        incr faults
    }
}
puts "ports: [dict size $skips] entries with no port, [dict size $pending] pending, $faults faults"
exit [expr {$faults > 0}]
