# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The fake board of ztcl::pi (src/pizero/cmd.zig): the commands of the
# subset for the Raspberry Pi Zero 2 W in the namespace ztcl::board, so
# a script of the subset runs in ztcl as it runs on the board. A pin
# follows the rule of the simulator: an output reads its latch, an
# input reads the level of `ztcl::pi::fake drive`, or 1 with its
# pull-up, or 0.

namespace eval ::ztcl::pi::fake {
    variable pins 28
    variable reserved {14 "the UART TX of puts" 15 "the UART RX of puts"}
    variable now 0
    variable input {}
    variable mode
    variable level
    variable drive
    array set mode {}
    array set level {}
    array set drive {}

    proc reset {} {
        variable now 0
        variable input {}
        foreach v {mode level drive} {
            variable $v
            ::array unset $v
            ::array set $v {}
        }
        return
    }

    # The text that ztcl::board::uart read gives, one byte at a time.
    proc input {text} {
        variable input
        append input $text
        return
    }

    # Drives a pin from outside: 0, 1, or "" to stop.
    proc drive {pin value} {
        variable drive
        if {$value eq ""} {
            unset -nocomplain drive($pin)
        } else {
            set drive($pin) [expr {$value ? 1 : 0}]
        }
        return
    }

    proc checkPin {pin {write 0}} {
        variable pins
        variable reserved
        if {![string is integer -strict $pin] || $pin < 0 || $pin >= $pins} {
            error "no such pin: $pin"
        }
        if {$write && [dict exists $reserved $pin]} {
            error "the pin is reserved on this board: pin $pin is [dict get $reserved $pin]"
        }
    }
}

namespace eval ::ztcl::board {
    namespace export pin uart
}

proc ::ztcl::board::array {name size {type int}} {
    if {$type ne "int"} {error "the type of an array is int on the Pi"}
    upvar #0 $name a
    for {set i 0} {$i < $size} {incr i} {set a($i) 0}
    return
}

proc ::ztcl::board::pin {sub pin args} {
    upvar #0 ::ztcl::pi::fake::mode mode ::ztcl::pi::fake::level level ::ztcl::pi::fake::drive drive
    switch -- $sub {
        mode {
            ::ztcl::pi::fake::checkPin $pin 1
            set m [lindex $args 0]
            if {[llength $args] != 1 || $m ni {in out pullup}} {error "usage: ztcl::board::pin mode PIN in|out|pullup"}
            set mode($pin) $m
            if {$m ne "out"} {set level($pin) [expr {$m eq "pullup"}]}
        }
        write {
            ::ztcl::pi::fake::checkPin $pin 1
            if {[llength $args] != 1} {error "usage: ztcl::board::pin write PIN 0|1"}
            set level($pin) [expr {[lindex $args 0] != 0}]
        }
        toggle {
            ::ztcl::pi::fake::checkPin $pin 1
            set level($pin) [expr {!([info exists level($pin)] && $level($pin))}]
        }
        read {
            ::ztcl::pi::fake::checkPin $pin
            set m [expr {[info exists mode($pin)] ? $mode($pin) : "in"}]
            if {$m eq "out"} {return [expr {[info exists level($pin)] ? $level($pin) : 0}]}
            if {[info exists drive($pin)]} {return $drive($pin)}
            return [expr {$m eq "pullup"}]
        }
        default {error "usage: ztcl::board::pin mode|write|read|toggle PIN ..."}
    }
    return
}

proc ::ztcl::board::uart {sub args} {
    switch -- $sub {
        read {
            upvar #0 ::ztcl::pi::fake::input input
            if {$input eq ""} {return -1}
            scan [string index $input 0] %c code
            set input [string range $input 1 end]
            return $code
        }
        write {
            puts -nonewline [format %c [expr {[lindex $args 0] & 255}]]
        }
        default {error "usage: ztcl::board::uart read|write ..."}
    }
    return
}

# `clock milliseconds` is the clock of the fake board, from 0 at the
# start. Each other form goes to the clock of the interpreter, when it
# has one.
if {[info commands ::ztcl::pi::fake::clock] eq ""} {
    if {[info commands ::clock] ne ""} {rename ::clock ::ztcl::pi::fake::clock}
    proc ::clock {args} {
        if {$args eq "milliseconds"} {return $::ztcl::pi::fake::now}
        if {[info commands ::ztcl::pi::fake::clock] eq ""} {
            error "clock of the fake board has only clock milliseconds: the other forms need the capability clock"
        }
        return [::ztcl::pi::fake::clock {*}$args]
    }
}

# `after MS` moves the clock of the fake board and waits for nothing.
if {[info commands ::ztcl::pi::fake::after] eq ""} {
    if {[info commands ::after] ne ""} {rename ::after ::ztcl::pi::fake::after}
    proc ::after {args} {
        if {[llength $args] == 1 && [string is integer -strict [lindex $args 0]]} {
            set ms [lindex $args 0]
            if {$ms > 0} {incr ::ztcl::pi::fake::now $ms}
            return
        }
        if {[info commands ::ztcl::pi::fake::after] eq ""} {
            error "after of the fake board takes only MS: the other forms need the capability event"
        }
        return [::ztcl::pi::fake::after {*}$args]
    }
}
