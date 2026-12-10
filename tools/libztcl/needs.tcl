# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Lists the Tcl functions that each program or shared library imports
# and that libztcl does not have. A slot with no function is "missing":
# the program loads, and the first call aborts with the slot name. A
# name outside the stubs tables and outside the extra functions of
# src/cext/app.zig is "absent": the dynamic loader stops the program.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/libztcl/needs.tcl FILE...
#
# The last table ranks the names by the count of files that need them.
# It reads the imports with `nm -D --undefined-only` (Linux).

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set src [file join $root src cext]

proc slurp {path} {
    set f [open $path rb]
    fconfigure $f -encoding utf-8
    set d [read $f]
    close $f
    return $d
}

set text [slurp [file join $src stubs.zig]]
regexp {const groups = \.\{(.*?)\};} $text - groups
set done {}
foreach {- f} [regexp -all -inline {@import\("(\w+\.zig)"\)} $groups] {
    foreach {- n} [regexp -all -inline {pub fn (\w+)\(} [slurp [file join $src $f]]] {
        dict set done $n 1
    }
}
set slots [slurp [file join $src slots.zig]]
set names {}
foreach {- n} [regexp -all -inline {\.name = "(\w+)"} $slots] {dict set names $n 1}
foreach {- n} [regexp -all -inline {(?n)^\s+"(\w+)",} $slots] {dict set names $n 1}
set extra {Tcl_Main Tcl_MainEx Tcl_PkgInitStubsCheck Tcl_GetMemoryInfo}
set rank {}
foreach path $argv {
    set out [exec nm -D --undefined-only $path]
    set imports {}
    foreach {- w} [regexp -all -inline {\yU (\S+)} $out] {
        set w [lindex [split $w @] 0]
        if {[regexp {^_?(Tcl|tcl)} $w]} {dict set imports $w 1}
    }
    set imports [lsort [dict keys $imports]]
    set missing {}
    set absent {}
    foreach n $imports {
        if {[dict exists $names $n] && ![dict exists $done $n]} {lappend missing $n}
        if {![dict exists $names $n] && $n ni $extra} {lappend absent $n}
    }
    set base [file tail $path]
    puts "$base: [llength $imports] Tcl imports, [llength $missing] missing, [llength $absent] absent"
    foreach n $missing {
        puts "  missing $n"
        dict set rank $n $base 1
    }
    foreach n $absent {
        puts "  absent $n"
        dict set rank $n $base 1
    }
}
if {[llength $argv] > 1} {
    puts "\n| Name | Files |\n|---|---|"
    set rows {}
    dict for {n files} $rank {lappend rows [list $n [lsort [dict keys $files]]]}
    set rows [lsort -index 0 $rows]
    set rows [lsort -integer -decreasing -command {apply {{a b} {expr {[llength [lindex $a 1]] - [llength [lindex $b 1]]}}}} $rows]
    foreach r $rows {
        lassign $r n files
        puts "| `$n` | [llength $files]: [join $files {, }] |"
    }
}
