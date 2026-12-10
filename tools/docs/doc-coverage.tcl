# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that each ztcl:: command of src/ has a reference page.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/doc-coverage.tcl
#
# The script finds each name `ztcl::NAME` that src/ registers as a
# command or as a module, and each page in docs/modules/. A command is
# covered when a page has a heading with its name, or a line that starts
# with its name. The test modules and the names of PENDING are skipped.
# The script exits with 1 when a command has no page.

namespace eval doccov {
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    # The test modules of the module table.
    variable SKIP {ztcl::hello ztcl::hello::greet ztcl::hellonet}
    # The commands whose pages are not written yet. Remove a name with its page.
    variable PENDING {}
    variable NAME {(?:register\(|\.name = )"(ztcl::[a-z0-9_:]+)"}
}

proc doccov::readfile {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    return $text
}

# Each .zig file of a folder and of the folders in it.
proc doccov::sources {dir} {
    set out [glob -nocomplain -directory $dir -types f *.zig]
    foreach sub [glob -nocomplain -directory $dir -types d *] {
        lappend out {*}[sources $sub]
    }
    return $out
}

proc doccov::main {} {
    variable root
    variable SKIP
    variable PENDING
    variable NAME
    set names {}
    foreach f [sources [file join $root src]] {
        foreach {all name} [regexp -all -inline $NAME [readfile $f]] { dict set names $name 1 }
    }
    set pages {}
    foreach p [glob -nocomplain -directory [file join $root docs modules] *.md] { lappend pages [readfile $p] }
    set pages [join $pages \n]
    set missing {}
    set count 0
    foreach n [lsort [dict keys $names]] {
        if {$n in $SKIP} continue
        incr count
        if {$n in $PENDING} continue
        # A subcommand of an ensemble is covered by the page of its parent.
        set top "ztcl::[lindex [split [string map {:: \x01} $n] \x01] 1]"
        set found 0
        foreach x [list $n $top] {
            if {[regexp -- "(?n)^(#+ .*|)$x\\y" $pages]} { set found 1; break }
        }
        if {!$found} { lappend missing $n }
    }
    foreach n $missing { puts "no reference page has $n" }
    puts "$count commands, [llength $PENDING] pending, [llength $missing] missing"
    return [expr {[llength $missing] ? 1 : 0}]
}

exit [doccov::main]
