# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! csv-report: sums a CSV of money by category and by month. It prints a
#! table, and it writes the report as JSON.
#!
#!   ztcl --root DIR --allow file,channels --scripts csvlib.tcl csv-report.tcl
#!       each DIR/*.csv: prints the table, and writes DIR/NAME.report.json
#!   ztcl --root DIR --allow file,channels --tclsh csv-report.tcl FILE.csv ?-json OUT.json?
#!       one file; with --tclsh the scripts must be below DIR
#!
#! With a root folder, `source` reads below the root only, so the first
#! form gives csvlib.tcl to the `ztcl` program as a script of its own. The
#! scripts of one command line share one interpreter.
#!
#! The tool reads and writes only below DIR. It has no network, no clock,
#! and no programs.
package require ztcl::json
if {[info commands csv::parse] eq ""} {
    source [file join [file dirname [info script]] csvlib.tcl]
}

proc run_one {in json} {
    set f [open $in]
    set rows [csv::parse [read $f]]
    close $f
    set r [report::build $rows]
    puts [report::text $r]
    if {$json ne ""} { write_json $r $json }
}

proc write_json {r path} {
    # The keys of the two maps come from the data, so the builders make
    # them, and raw puts them in the object of the schema.
    foreach key {by_category by_month} {
        set members {}
        dict for {k v} [dict get $r $key] { lappend members $k [ztcl::json number $v] }
        dict set r $key [ztcl::json object {*}$members]
    }
    set schema {object {rows int skipped int total number by_category raw by_month raw}}
    set out [open $path w]
    puts $out [ztcl::json pretty [ztcl::json encode -schema $schema $r]]
    close $out
}

if {[info exists argv] && [llength $argv]} {
    set json ""
    if {[set i [lsearch $argv -json]] >= 0} { set json [lindex $argv $i+1] }
    run_one [lindex $argv 0] $json
} else {
    # No arguments, as when the `ztcl` program runs the script with no --tclsh: each CSV at the
    # top of the root folder gets its report.
    foreach in [lsort [glob -nocomplain -types f /*.csv]] {
        puts "== [file tail $in]"
        run_one $in [file rootname $in].report.json
    }
}
