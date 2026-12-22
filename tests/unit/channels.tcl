# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The cases of the channels: the line ends of the input.

test {gets and read in the mode auto drop an LF that comes after the CR in a later read} {
    lassign [chan pipe] r w
    fconfigure $w -translation binary -buffering none
    fconfigure $r -translation auto -blocking 0
    puts -nonewline $w "a\r"
    set out [list [gets $r]]
    puts -nonewline $w "\nbc\r"
    lappend out [read $r]
    puts -nonewline $w "\nd\n"
    lappend out [gets $r] [gets $r]
    close $w
    close $r
    set out
} {a {bc
} d {}} -allow channels

test {an error of finalize of a transform is the result of chan pop, and the error of close} {
    namespace eval ::popf {
        proc initialize {c m} {return {initialize finalize read write}}
        proc read {c b} {return $b}
        proc write {c b} {return $b}
        proc finalize c {error boom}
        namespace ensemble create
        namespace export *
    }
    lassign [chan pipe] r ch
    chan push $ch ::popf
    set out [list [catch {chan pop $ch} m] $m]
    chan push $ch ::popf
    lappend out [catch {close $ch} m] $m
    close $r
    namespace delete ::popf
    set out
} {0 boom 1 boom} -allow channels

test {seek and tell with a place past the range of a wide integer} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch read write seek}}
            read {return abc}
            write {string length [lindex $args 0]}
            seek {return 9223372036854775807}
        }
    }
    set c [chan create {read write} h]
    puts -nonewline $c abc
    set out [tell $c]
    flush $c
    read $c 1
    lappend out [catch {seek $c -9223372036854775808 current} m] [string map [list $c C] $m]
    close $c
    set out
} {9223372036854775807 1 {error during seek on "C": invalid argument}} -allow channels -ztcl {the sum in tclsh wraps}
