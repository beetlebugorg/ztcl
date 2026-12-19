# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the size of each Zig file of src/ (ztcl#537). A file has at
# most 2,000 lines. A file of tools/build/file-size.tsv has at most the
# lines of its row. A file that grows past its limit fails the check:
# split it by concern (docs/dev/architecture.md), not past the limit.
#
#   ztcl --allow file,channels --tclsh tools/build/file-size.tcl ?ROOT?

set root [expr {[llength $argv] ? [lindex $argv 0] : "."}]
set limit 2000
set rows [dict create]
set f [open [file join $root tools build file-size.tsv]]
foreach line [split [read $f] \n] {
    if {$line eq "" || [string index $line 0] eq "#"} continue
    lassign [split $line \t] path most
    dict set rows $path $most
}
close $f

proc walk {dir} {
    set out {}
    foreach p [lsort [glob -nocomplain -directory $dir *]] {
        if {[file isdirectory $p]} {
            lappend out {*}[walk $p]
        } elseif {[file extension $p] eq ".zig"} {
            lappend out $p
        }
    }
    return $out
}

set bad 0
set seen {}
foreach p [walk [file join $root src]] {
    set rel [string range $p [string length $root/] end]
    set f [open $p]
    set n [llength [split [string trimright [read $f] \n] \n]]
    close $f
    set most [expr {[dict exists $rows $rel] ? [dict get $rows $rel] : $limit}]
    if {[dict exists $rows $rel]} { lappend seen $rel }
    if {$n > $most} {
        puts "file-size: $rel has $n lines, more than $most: split it by concern (docs/dev/architecture.md)"
        set bad 1
    }
}
dict for {rel most} $rows {
    if {$rel ni $seen} {
        puts "file-size: tools/build/file-size.tsv has a row for $rel, which is not in src/: remove the row"
        set bad 1
    }
}
if {$bad} { exit 1 }
puts "file-size: ok"
