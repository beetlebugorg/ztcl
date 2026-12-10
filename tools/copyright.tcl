# Copyright (c) 2026 The ztcl authors
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that each header of the project has its copyright line.
#
# Use: ztcl --allow file,channels,exec --tclsh tools/copyright.tcl ?HOLDER?
#
# The script reads each file that git tracks. In the first 300 lines of a
# file, each comment line with the SPDX identifier BSD-2-Clause (alone, or
# with AND and more identifiers) must come after a line with
# "Copyright (c) YEAR HOLDER". HOLDER is "Jeremy Collins" by default.
# The lines of a generator that writes such a header count too. A file of
# another project has another identifier, and the check skips it.
# The script prints each file without the line and ends with the code 1.

set holder [expr {[llength $argv] ? [lindex $argv 0] : "Jeremy Collins"}]
set spdx {^\s*(?://!|//|#|\*|/\*|--|rem|REM|;)\s*SPDX-License-Identifier:\s*BSD-2-Clause(?: AND [A-Za-z0-9.-]+)*(?:\s*\*/)?\s*$}
set copy "^.*Copyright \\(c\\) \[0-9\]{4}(?:-\[0-9\]{4})? [string map {( \\( ) \\) . \\.} $holder]"
set bad {}
set n 0
foreach f [split [exec git ls-files] \n] {
    if {$f eq "" || [regexp {\.(md|json|tsv|txt|svg|png|jpg|ttf|otf|woff2?|wasm|pdf|gz|zip)$} $f]} continue
    if {[string match licenses/* $f] || ![file isfile $f]} continue
    if {[catch {
        set ch [open $f r]
        fconfigure $ch -translation auto -encoding utf-8 -profile replace
        set lines [split [read $ch 65536] \n]
        close $ch
    }]} continue
    set prev ""
    foreach l [lrange $lines 0 299] {
        if {[regexp $spdx $l]} {
            incr n
            if {![regexp $copy $prev]} {lappend bad $f}
        }
        set prev $l
    }
}
foreach f [lsort -unique $bad] {puts "no copyright line: $f"}
puts "$n headers, [llength [lsort -unique $bad]] files without the copyright line"
exit [expr {[llength $bad] > 0}]
