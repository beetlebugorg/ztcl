# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds and runs the C examples of the pages of the Tcl C API
# (docs/capi/, ztcl#2407) against the libtcl8.6 of the system and against
# libztcl, and checks that each output equals the output of the page.
#
#   zig build libztcl
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/docs/capi-check.tcl ?PAGE ...?
#
# An example is the C block after a line <!-- capi example -->, and its
# output is the next text block. The line <!-- capi example: tcl-only -->
# marks a function that libztcl does not have yet: the example runs only
# against Tcl. Each program is built once with cc and the headers of Tcl
# 8.6 and TCL_THREADS, as an extension of a threaded Tcl is, linked with
# its libtcl8.6, and run twice: as built, and with LD_LIBRARY_PATH on the lib
# folder of libztcl (LIBZTCL, zig-out/lib by default). The exit code is
# the count of failures.
#
# With TCL9, the folder of a built Tcl 9 source tree (its generic/ and
# unix/ folders), each program is also built with those headers, linked
# with its libtcl9.1, and run on it and on the libtcl9.1 of libztcl
# (LIBZTCL9, zig-out/lib by default).

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source [file join $root tools lib run.tcl]
source [file join $root tools lib cext.tcl]
# The headers and the library of Tcl 8.6 come from the tclConfig.sh of
# tclsh8.6 (TCLSH), as for the C package checks. TCL_INCLUDE gives the
# headers in place of it. With no Tcl 8.6 for development, the check
# skips.
if {![info exists env(TCLSH)]} {set env(TCLSH) tclsh8.6}
if {[catch {cext::init} msg] || ![string match *tcl8.6* $cext::libspec]} {
    puts "capi-check: skip: no Tcl 8.6 for development (tclsh8.6 and its tclConfig.sh)"
    exit 0
}
set inc [expr {[info exists env(TCL_INCLUDE)] ? [list -I$env(TCL_INCLUDE)] : $cext::include}]
set lib [expr {[info exists env(LIBZTCL)] ? $env(LIBZTCL) : [file join $root zig-out lib]}]
set tcl9 [expr {[info exists env(TCL9)] ? $env(TCL9) : ""}]
set lib9 [expr {[info exists env(LIBZTCL9)] ? $env(LIBZTCL9) : [file join $root zig-out lib]}]
set pages $argv
if {![llength $pages]} {set pages [lsort [glob -directory [file join $root docs capi] *.md]]}

# The examples of a page: a list of {line tag code output}.
proc examples {path} {
    set f [open $path]
    set lines [split [read $f] \n]
    close $f
    set out {}
    set n [llength $lines]
    for {set i 0} {$i < $n} {incr i} {
        if {![regexp {^<!-- capi example(?:: ([a-z-]+))? -->$} [lindex $lines $i] - tag]} continue
        set at [expr {$i + 1}]
        set blocks {}
        set j [expr {$i + 1}]
        while {[llength $blocks] < 4 && $j < $n} {
            if {[regexp {^```(c|text)$} [lindex $lines $j] - kind]} {
                set body {}
                incr j
                while {$j < $n && [lindex $lines $j] ne "```"} {lappend body [lindex $lines $j]; incr j}
                lappend blocks $kind [join $body \n]
            }
            incr j
        }
        if {[lindex $blocks 0] ne "c" || [lindex $blocks 2] ne "text"} {
            error "$path:$at: a capi example needs a c block and then a text block"
        }
        lappend out [list $at $tag [lindex $blocks 1] [lindex $blocks 3]]
        set i $j
    }
    return $out
}

proc run {cmd env_lib} {
    if {$env_lib ne ""} {set cmd [list env LD_LIBRARY_PATH=$env_lib {*}$cmd]}
    if {[catch {exec {*}$cmd 2>@1} out]} {return [list 1 $out]}
    return [list 0 $out]
}

set tmp [file join [file dirname $lib] capi-check]
file mkdir $tmp
set fails 0
set count 0
foreach page $pages {
    foreach ex [examples $page] {
        lassign $ex at tag code want
        incr count
        set name [file rootname [file tail $page]]-$at
        set c [file join $tmp $name.c]
        set exe [file join $tmp $name]
        set f [open $c w]; puts $f $code; close $f
        set builds [list 8.6 $exe [list {*}$inc $c {*}$cext::libspec] $lib]
        if {$tcl9 ne ""} {
            lappend builds 9.1 $exe-9 [list -I$tcl9/generic $c -L$tcl9/unix -ltcl9.1 \
                -Wl,--enable-new-dtags,-rpath,$tcl9/unix] $lib9
        }
        foreach {ver out flags zlib} $builds {
            if {[catch {exec {*}$cext::cc -o $out -DTCL_THREADS=1 {*}$flags 2>@1} msg]} {
                puts "FAIL $page:$at: build for Tcl $ver: $msg"
                incr fails
                continue
            }
            set runs [list "Tcl $ver" ""]
            if {$tag ne "tcl-only"} {lappend runs "libztcl $ver" $zlib}
            foreach {who path} $runs {
                lassign [run [list $out] $path] code got
                if {$code || $got ne $want} {
                    puts "FAIL $page:$at on $who\n  got:  $got\n  want: $want"
                    incr fails
                }
            }
        }
    }
}
puts "capi-check: $count examples, $fails failures"
exit [expr {min($fails, 255)}]
