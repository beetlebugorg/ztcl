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

# An fcopy with no -command keeps its channels busy, as one with -command.
test {a handler of fcopy cannot use the channels of the copy} {
    proc in {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch read}}
            read {
                switch [incr ::d] {
                    1 {
                        foreach s {{read $::i 1} {puts $::o x} {flush $::o} {seek $::o 0} {fcopy $::i $::o} {tell $::i} {fconfigure $::o -buffersize 9} {fconfigure $::o -buffersize}} {
                            catch $s m
                            lappend ::log [string map [list $::i I $::o O {file busy} {device or resource busy}] $m]
                        }
                        return abc
                    }
                    default {return {}}
                }
            }
        }
    }
    proc out {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch write}}
            write {string length [lindex $args 0]}
        }
    }
    set i [chan create read in]
    set o [chan create write out]
    fconfigure $i -translation binary
    fconfigure $o -translation binary
    set out [list [fcopy $i $o] [catch {puts $o x; flush $o}] {*}$log]
    close $i
    close $o
    set out
} {3 0 {error reading "I": device or resource busy} {error writing "O": device or resource busy} {error flushing "O": device or resource busy} {error during seek on "O": device or resource busy} {channel "I" is busy} -1 {unable to set channel options: background copy in progress} 4096} -allow channels

# A write method that writes to its own channel or gives EAGAIN.
set setup {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch write}}
            watch {lappend ::log $args}
            write {
                set s [lindex $args 0]
                lappend ::log [string map {\n .} $s]
                switch [lindex $::plan [incr ::d]] {
                    nested {puts $ch more; flush $ch}
                    both {puts $ch more; flush $ch; error EAGAIN}
                    wait {error EAGAIN}
                    part {return 2}
                }
                return [string length $s]
            }
        }
    }
    set d -1
    set log {}
}
test {a flush in the write method, which then gives EAGAIN} {
    set plan both
    set c [chan create write h]
    puts $c hello
    flush $c
    close $c
    set log
} {hello. hello. more. write {{}}} -allow channels -setup $setup
test {a flush in the write method that gives EAGAIN} {
    set plan {nested wait}
    set c [chan create write h]
    puts $c hello
    flush $c
    lappend log |
    close $c
    set log
} {hello. hello. write {{}} more. |} -allow channels -setup $setup -ztcl {tclsh leaves out the last watch}
test {a flush in the write method after a part of the bytes} {
    set plan {part nested}
    set c [chan create write h]
    puts $c hello
    flush $c
    close $c
    set log
} {hello. llo. llo. more.} -allow channels -setup $setup
set own {
    proc own {op ch args} {
        if {$op eq "initialize"} {return {initialize finalize watch write}}
        if {$op ne "write"} return
        lappend ::log [lindex $args 0]
        if {[llength $::log] > 20} {error "no end"}
        puts -nonewline $ch $::more
        return [string length [lindex $args 0]]
    }
    set log {}
}
test {a flush ends when each call of the write method writes again} {
    set more x
    set c [chan create write own]
    puts -nonewline $c ABC
    flush $c
    lappend log [chan pending output $c]
    flush $c
    lappend log [chan pending output $c]
} {ABC 1 x 1} -allow channels -setup $own
test {a flush writes the full buffers of the write method} {
    set more x
    set c [chan create write own]
    fconfigure $c -buffersize 10
    puts -nonewline $c ABC
    set more 0123456789ab
    flush $c
    lappend log |
    set more {}
    flush $c
    lindex $log 2
} 0123456789 -allow channels -setup {
    proc own {op ch args} {
        if {$op eq "initialize"} {return {initialize finalize watch write}}
        if {$op ne "write"} return
        lappend ::log [lindex $args 0]
        set new $::more
        set ::more {}
        puts -nonewline $ch $new
        return [string length [lindex $args 0]]
    }
    set log {}
}
test {output that waits after EAGAIN goes at the write event} {
    set plan wait
    set c [chan create write h]
    puts $c a
    flush $c
    puts $c b
    flush $c
    lappend log |
    chan postevent $c write
    lappend log |
    close $c
    lrange $log 0 4
} {a. write | a.b. {{}}} -allow channels,event -setup $setup -ztcl {tclsh keeps the line ends of its two buffers apart}
test {a write method gets at most -buffersize bytes} {
    set plan {}
    set c [chan create write h]
    fconfigure $c -buffersize 10
    puts -nonewline $c [string repeat a 25]
    lappend log |
    close $c
    set log
} {aaaaaaaaaa aaaaaaaaaa | aaaaa} -allow channels -setup $setup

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

# A channel that can seek has one place for its reads and its writes, so a
# read writes the output first. With no `seek`, the output waits for a flush.
foreach {seek want} {seek {{write read} {write read}} {} {read {read write}}} {
    test "a read of a channel of a handler, with the method {$seek} (#2618)" [string map [list SEEK $seek] {
        proc h {op c args} {
            lappend ::log $op
            switch $op {
                initialize {return {initialize finalize watch read write SEEK}}
                read {return "abc\n"}
                write {return [string length [lindex $args 0]]}
                seek {return 0}
            }
        }
        set c [chan create {read write} h]
        fconfigure $c -translation lf -buffering full
        set log {}
        puts $c out
        gets $c
        set before $log
        flush $c
        set r [list $before $log]
        close $c
        set r
    }] $want -allow channels
}
test {a channel takes each encoding of Unicode (io-18)} {
    set out {}
    foreach e {utf-16be utf-16le ucs-2 ucs-2be ucs-2le utf-32 utf-32be utf-32le cesu-8} {
        lassign [chan pipe] f g; fconfigure $g -encoding $e -translation crlf; puts $g "a\u010a"; puts $g \u20ac; close $g
        fconfigure $f -translation binary; set raw [read $f]; close $f
        lassign [chan pipe] f g; fconfigure $g -translation binary; puts -nonewline $g $raw; close $g
        fconfigure $f -encoding $e; set lines [list [gets $f] [gets $f] [gets $f] [eof $f]]; close $f
        lappend out [expr {$raw eq [encoding convertto $e "a\u010a\r\n\u20ac\r\n"]}] [expr {$lines eq [list a\u010a \u20ac {} 1]}]
    }
    set out
} [lrepeat 18 1] -tcl 9.1 -allow channels
test {the bytes of a character come one by one in each encoding of Unicode} {
    set out {}
    foreach e {utf-16be utf-32le} {
        lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding $e -translation auto; fconfigure $b -translation binary -buffering none
        set got {}; foreach c [split [encoding convertto $e "x\r\ny\U1F600\nz"] ""] {puts -nonewline $b $c; append got [read $a]}
        close $b; close $a; lappend out [expr {$got eq "x\ny\U1F600\nz"}]
    }
    set out
} {1 1} -tcl 9.1 -allow channels
test {the character of -eofchar is a whole one in UTF-16 (io-48)} {
    set out {}
    foreach {e b} {utf-16le \r\0a\nb\0 utf-16le b\0a\0b\0 utf-16be \0ba\0\0a\0b utf-32le b\0\0\0a\1\0\0a\0\0\0b\0\0\0} {
        lassign [chan pipe] f g; fconfigure $g -translation binary; puts -nonewline $g [subst $b]; close $g
        fconfigure $f -encoding $e -eofchar a; lappend out [string length [read $f]]; close $f
    }
    set out
} {3 1 2 2} -tcl 9.1 -allow channels
test {a count takes a CR LF as one character with crlf, also with an encoding} {
    set out {}
    foreach e {unicode shiftjis utf-8} {
        lassign [chan pipe] f g; fconfigure $g -encoding $e -translation crlf; puts $g a; puts $g ""; puts -nonewline $g \rb\r; close $g
        fconfigure $f -encoding $e -translation crlf -buffersize 11
        set got {}; while {[set c [read $f 1]] ne ""} {lappend got [scan $c %c]}; close $f; lappend out $got
    }
    set out
} [lrepeat 3 {97 10 10 13 98 13}] -allow channels
test {gets waits for the rest of a character that is cut, and calls it no error} {
    set out {}
    foreach {e n} {unicode 3 shiftjis 2 utf-8 3} {
        lassign [chan pipe] f g; fconfigure $f -blocking 0 -encoding $e; fconfigure $g -translation binary -buffering none
        set b [encoding convertto $e "a\u3042\n"]
        puts -nonewline $g [string range $b 0 $n-1]; lappend out [gets $f x] [fblocked $f]
        puts -nonewline $g [string range $b $n end]; lappend out [gets $f x] [expr {$x eq "a\u3042"}]; close $f; close $g
    }
    set out
} {-1 1 2 1 -1 1 2 1 -1 1 2 1} -allow channels
test {the header of gzip has its own flags (io-29)} {
    set out {}
    foreach h {{} {crc 1} {type text} {type text crc 1 filename a time 7}} {
        set z [zlib gzip a -header $h]; zlib gunzip $z -headerVar v
        set s [zlib stream gunzip]; $s put $z; $s get; lappend out [lsort -stride 2 $v] [lsort -stride 2 [$s header]]; $s close
    }
    set out
} {{crc 0 os 0 size 1 type binary} {crc 0 os 0 type binary} {crc 1 os 0 size 1 type binary} {crc 1 os 0 type binary} {crc 0 os 0 size 1 type text} {crc 0 os 0 type text} {crc 1 filename a os 0 size 1 time 7 type text} {crc 1 filename a os 0 time 7 type text}} -allow channels
