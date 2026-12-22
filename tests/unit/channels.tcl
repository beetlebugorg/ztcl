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

# A script of a channel handler that uses its own channel (the bytes of the
# handler are all A, or all of them in the order of the writes).
test {a read in the read handler of the same channel leaves no foreign byte in the buffer} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch read}}
            read {
                if {[incr ::d] < 9} {read $ch 1}
                return [string repeat A [lindex $args 0]]
            }
        }
    }
    set c [chan create read h]
    fconfigure $c -buffersize 1000000 -translation binary
    set x [read $c 100000]
    set out [list [string length $x] [string length [string map {A {}} $x]]]
    fconfigure $c -buffersize 10
    lappend out [read $c 3]
    close $c
    set out
} {100000 0 AAA} -allow channels

test {gets finds the line end after a read in the handler took bytes} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch read}}
            read {
                switch [incr ::d] {
                    1 {return abcdef}
                    2 {lappend ::log [read $ch 5]; return "g\nh"}
                    3 {return "\n"}
                }
            }
        }
    }
    set c [chan create read h]
    set out [list [gets $c] [gets $c] $log]
    close $c
    set out
} {fg h abcde} -allow channels

test {a read in the read method of a transform leaves no foreign byte} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize read}}
            read {
                if {[incr ::d] < 9} {read $::r 1}
                return [string repeat A 9000]
            }
        }
    }
    lassign [chan pipe] r w
    fconfigure $w -translation binary
    puts -nonewline $w [string repeat x 20000]
    close $w
    fconfigure $r -translation binary -buffersize 1000
    chan push $r h
    set x [read $r]
    close $r
    list [expr {[string length $x] > 9000}] [string length [string map {A {}} $x]]
} {1 0} -allow channels

test {a write and a flush in the write handler, which then gives EAGAIN} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch write}}
            watch {lappend ::log $args}
            write {
                if {[incr ::d] == 1} {puts $ch more; flush $ch; error EAGAIN}
                lappend ::log [lindex $args 0]
                return [string length [lindex $args 0]]
            }
        }
    }
    set c [chan create write h]
    puts $c hello
    set out [list [catch {flush $c} m] $m]
    close $c
    lappend out [string map {\n .} $log]
} {0 {} {more. write hello. {{}}}} -allow channels -ztcl {tclsh writes hello again in the flush of the handler}

test {a flush in the write handler gives EAGAIN, and the write goes on} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch write}}
            watch {}
            write {
                switch [incr ::d] {
                    1 {puts $ch more; flush $ch}
                    2 {error EAGAIN}
                }
                append ::log [lindex $args 0]
                return [string length [lindex $args 0]]
            }
        }
    }
    set c [chan create write h]
    puts $c hello
    flush $c
    close $c
    string map {\n .} $log
} hello.more. -allow channels -ztcl {tclsh writes hello again in the flush of the handler}

test {a write in the write handler keeps the bytes and their order} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch write}}
            write {
                if {[incr ::d] == 1} {puts -nonewline $ch [string repeat B 5000]}
                append ::log [string range [lindex $args 0] 0 999]
                return [expr {min(1000, [string length [lindex $args 0]])}]
            }
        }
    }
    set c [chan create write h]
    fconfigure $c -buffersize 3000 -translation binary
    puts -nonewline $c [string repeat A 3500]
    close $c
    list [string length $log] [string length [string trimleft $log A]] [string length [string trimright $log B]]
} {8500 5000 3500} -allow channels

test {the output handler of fcopy reads the input channel} {
    proc in {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch read}}
            read {if {[incr ::d] > 3} {return {}}; return [string repeat $::d 10]}
        }
    }
    proc out {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch write}}
            write {append ::log [lindex $args 0] ([read $::i 5]); return [string length [lindex $args 0]]}
        }
    }
    set i [chan create read in]
    set o [chan create write out]
    fconfigure $i -translation binary
    fconfigure $o -translation binary -buffering none
    set out [list [fcopy $i $o] $log]
    close $i
    close $o
    set out
} {20 1111111111(22222)22222(33333)33333()} -allow channels -ztcl {the input of a copy is busy in tclsh}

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
