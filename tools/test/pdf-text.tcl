# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares the words of `ztcl::pdf extract` with those of pdftotext of
# Poppler, page by page, for each PDF file given:
#
#   zig-out/bin/ztcl --allow file,channels,exec,package --tclsh \
#     tools/test/pdf-text.tcl ?-v? FILE ...
#
# For each file it prints the recall (the words of pdftotext that
# extract finds too) and the precision (the words of extract that
# pdftotext finds too), with the words as multisets of each page. With
# -v it prints the words that differ on each page under 95% recall.
# With no pdftotext it prints "skip" and exits with 0. CI does not run it.

package require ztcl::pdf

if {[catch {exec pdftotext -v 2>@1}]} {
    if {[catch {exec which pdftotext}]} {
        puts "skip: no pdftotext"
        exit 0
    }
}
set verbose 0
if {[lindex $argv 0] eq "-v"} {
    set verbose 1
    set argv [lrange $argv 1 end]
}

proc bag {text} {
    set b [dict create]
    foreach w [regexp -all -inline {\S+} $text] { dict incr b $w }
    return $b
}

# The common count of two multisets of words, and the size of each.
proc compare {bo bt} {
    set both 0; set no 0; set nt 0
    dict for {w n} $bo {
        incr no $n
        if {[dict exists $bt $w]} { incr both [expr {min($n, [dict get $bt $w])}] }
    }
    dict for {w n} $bt { incr nt $n }
    list $both $no $nt
}

proc differ {from to} {
    set out {}
    dict for {w n} $from {
        if {![dict exists $to $w] || [dict get $to $w] < $n} { lappend out $w }
    }
    lrange $out 0 12
}

foreach file $argv {
    set f [open $file rb]; set data [read $f]; close $f
    if {[catch {ztcl::pdf open $data} d]} {
        puts [format "%-40s %s" [file tail $file] $d]
        continue
    }
    set theirs [split [string trimright [exec pdftotext -q -enc UTF-8 $file -] \f] \f]
    set both 0; set no 0; set nt 0
    set n [ztcl::pdf pages $d]
    for {set p 1} {$p <= $n} {incr p} {
        set bo [bag [ztcl::pdf extract $d $p]]
        set bt [bag [lindex $theirs [expr {$p - 1}]]]
        lassign [compare $bo $bt] b o t
        incr both $b; incr no $o; incr nt $t
        if {$verbose && $t > 0 && $b < 0.95 * $t} {
            puts "  page $p: missing [differ $bt $bo]; extra [differ $bo $bt]"
        }
    }
    ztcl::pdf delete $d
    set r [expr {$nt ? 100.0 * $both / $nt : 100.0}]
    set pr [expr {$no ? 100.0 * $both / $no : 100.0}]
    puts [format "%-40s pages %4d  recall %6.2f%%  precision %6.2f%%  (%d words)" [file tail $file] $n $r $pr $nt]
}
