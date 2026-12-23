# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that no table keeps an entry with no value after an error
# (ztcl#2613).
#
# Use: ztcl --allow file,channels,exec --tclsh tools/getorput.tcl ?FILE ...?
#
# `getOrPut` makes the entry first, and its value is undefined until the
# caller sets it. When a step between the two fails, the entry stays, and a
# later walk of the table reads it. For each call in a Zig file of src/, the
# script reads the lines after it, to the end of the block:
#
# 1. A line that sets the value ends the search: the call is right.
# 2. An `errdefer` or a `catch` that takes the entry out of the table, with
#    `remove`, `removeByPtr`, or `pop` in the next 4 lines, is right too.
# 3. Any other `try`, `catch`, or `orelse return` before that is a fault.
#
# A table that goes away with the error needs no such care. The comment
# `// getOrPut: REASON` before the call says so, and the script skips it.
# The search is by line, so it is a help for the reader and no proof.

set files $argv
if {![llength $files]} {set files [split [exec git ls-files src] \n]}
set bad 0
set calls 0
foreach f $files {
    if {![string match *.zig $f] || [string match *tests* $f]} continue
    set ch [open $f r]
    fconfigure $ch -encoding utf-8 -profile replace
    set lines [split [read $ch] \n]
    close $ch
    set at -1
    foreach line $lines {
        incr at
        if {![regexp {^(\s*)(?:const|var) (\w+) = .*\.getOrPut\w*\(} $line - indent v]} continue
        incr calls
        if {[regexp {^\s*// getOrPut: \S} [lindex $lines $at-1]]} continue
        set width [string length $indent]
        for {set j [expr {$at + 1}]} {$j < [llength $lines]} {incr j} {
            regsub {//.*} [lindex $lines $j] {} l
            if {[string trim $l] eq ""} continue
            if {[string length $l] - [string length [string trimleft $l]] < $width} break
            set next [join [lrange $lines $j $j+4] \n]
            if {[regexp {\m(errdefer|catch)\M} $l] && [regexp {\.(remove|removeByPtr|pop|swapRemove)\(} $next]} break
            if {[regexp {\m(try|catch)\M|orelse return} $l]} {
                puts "$f:[expr {$at + 1}]: line [expr {$j + 1}] can fail before the value of the entry is set"
                incr bad
                break
            }
            if {[regexp "\\m$v\\.value_ptr(\\.\\*)? = " $l]} break
        }
    }
}
puts "$calls calls of getOrPut, $bad with a fault"
if {!$calls} {puts "no call: is this the folder of the project?"}
exit [expr {$bad || !$calls}]
