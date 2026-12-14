# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The fake board of ztcl::avr (src/avr/cmd.zig): the commands of the AVR
# subset in the namespace avr, so a script of the subset runs in ztcl.
# The board is mega2560 until `ztcl::avr::fake board NAME`.

namespace eval ::ztcl::avr::fake {
    variable board mega2560
    variable info {}
    variable now 0
    variable input {}
    variable mode
    variable level
    variable drive
    variable adc
    variable eeprom
    array set mode {}
    array set level {}
    array set drive {}
    array set adc {}
    array set eeprom {}

    proc reset {} {
        variable now 0
        variable input {}
        foreach v {mode level drive adc eeprom} {
            variable $v
            ::array unset $v
            ::array set $v {}
        }
        variable board
        variable info [::ztcl::avr::board $board]
        return
    }

    proc board {{name ""}} {
        variable board
        if {$name ne ""} {
            ::ztcl::avr::board $name
            set board $name
            reset
        }
        return $board
    }

    # The text that avr::uart read gives, one byte at a time.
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

    proc setAdc {channel value} {
        variable adc
        set adc($channel) $value
        return
    }

    # The level of each pin that the script made an output.
    proc outputs {} {
        variable mode
        variable level
        set out {}
        foreach pin [lsort -integer [::array names mode]] {
            if {$mode($pin) eq "out"} {
                lappend out $pin [expr {[info exists level($pin)] ? $level($pin) : 0}]
            }
        }
        return $out
    }

    proc checkPin {pin {write 0}} {
        variable info
        if {![string is integer -strict $pin] || $pin < 0 || $pin >= [dict get $info pins]} {
            error "no such pin: $pin"
        }
        if {$write && [dict exists [dict get $info reserved] $pin]} {
            error "the pin is reserved on this board: pin $pin is [dict get $info reserved $pin]"
        }
    }

    namespace export reset board input drive setAdc outputs
    namespace ensemble create -map {
        reset reset board board input input drive drive adc setAdc outputs outputs
    }
    reset
}

namespace eval ::avr {}

proc ::avr::array {name size {type int}} {
    if {$type ni {int double}} {error "the type of an array is int or double"}
    upvar #0 $name a
    set zero [expr {$type eq "int" ? 0 : 0.0}]
    for {set i 0} {$i < $size} {incr i} {set a($i) $zero}
    return
}

# Frees the reserved pins of GROUP on the board, such as stepper.
proc ::avr::claim {group} {
    upvar #0 ::ztcl::avr::fake::info info
    set reserved [dict get $info reserved]
    set found 0
    dict for {pin g} [dict get $info groups] {
        if {$g eq $group} {
            dict unset reserved $pin
            set found 1
        }
    }
    if {!$found} {error "[dict get $info name] has no pins of the group \"$group\" to claim"}
    dict set info reserved $reserved
    return
}

proc ::avr::pin {sub pin args} {
    upvar #0 ::ztcl::avr::fake::mode mode ::ztcl::avr::fake::level level ::ztcl::avr::fake::drive drive
    switch -- $sub {
        mode {
            ::ztcl::avr::fake::checkPin $pin 1
            set m [lindex $args 0]
            if {[llength $args] != 1 || $m ni {in out pullup}} {error "usage: avr::pin mode PIN in|out|pullup"}
            set mode($pin) $m
            if {$m ne "out"} {set level($pin) [expr {$m eq "pullup"}]}
        }
        write {
            ::ztcl::avr::fake::checkPin $pin 1
            if {[llength $args] != 1} {error "usage: avr::pin write PIN 0|1"}
            set level($pin) [expr {[lindex $args 0] != 0}]
        }
        toggle {
            ::ztcl::avr::fake::checkPin $pin 1
            set level($pin) [expr {!([info exists level($pin)] && $level($pin))}]
        }
        read {
            ::ztcl::avr::fake::checkPin $pin
            set m [expr {[info exists mode($pin)] ? $mode($pin) : "in"}]
            if {$m eq "out"} {return [expr {[info exists level($pin)] ? $level($pin) : 0}]}
            if {[info exists drive($pin)]} {return $drive($pin)}
            return [expr {$m eq "pullup"}]
        }
        default {error "usage: avr::pin mode|write|read|toggle PIN ..."}
    }
    return
}

proc ::avr::adc {channel} {
    upvar #0 ::ztcl::avr::fake::adc adc ::ztcl::avr::fake::info info
    if {$channel < 0 || $channel >= [dict get $info analog]} {error "no such ADC channel: $channel"}
    expr {[info exists adc($channel)] ? $adc($channel) : 0}
}

proc ::avr::millis {} {
    return $::ztcl::avr::fake::now
}

proc ::avr::delay {ms} {
    if {$ms > 0} {incr ::ztcl::avr::fake::now $ms}
    return
}

# `after MS` waits on the clock of the fake board, as on the chip. Each
# other form of after goes to the after of the interpreter, when it has
# one.
if {[info commands ::ztcl::avr::fake::after] eq ""} {
    if {[info commands ::after] ne ""} {rename ::after ::ztcl::avr::fake::after}
    proc ::after {args} {
        if {[llength $args] == 1 && [string is integer -strict [lindex $args 0]]} {
            return [::avr::delay [lindex $args 0]]
        }
        if {[info commands ::ztcl::avr::fake::after] eq ""} {
            error "after of the fake board takes only MS: the other forms need the capability event"
        }
        return [::ztcl::avr::fake::after {*}$args]
    }
}

proc ::avr::uart {sub args} {
    switch -- $sub {
        read {
            upvar #0 ::ztcl::avr::fake::input input
            if {$input eq ""} {return -1}
            set c [string index $input 0]
            set input [string range $input 1 end]
            scan $c %c code
            return $code
        }
        write {
            puts -nonewline [format %c [expr {[lindex $args 0] & 255}]]
        }
        default {error "usage: avr::uart read|write ..."}
    }
    return
}

proc ::avr::eeprom {sub addr args} {
    upvar #0 ::ztcl::avr::fake::eeprom mem ::ztcl::avr::fake::info info
    if {$addr < 0 || $addr >= [dict get $info eeprom]} {error "EEPROM address out of range: $addr"}
    switch -- $sub {
        read {return [expr {[info exists mem($addr)] ? $mem($addr) : 255}]}
        write {set mem($addr) [expr {[lindex $args 0] & 255}]}
        default {error "usage: avr::eeprom read|write ADDR ..."}
    }
    return
}

