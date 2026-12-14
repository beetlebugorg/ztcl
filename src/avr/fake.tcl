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
        variable lcd [lrepeat 4 [string repeat " " 16]]
        variable lcd_row 0
        variable lcd_col 0
        # The frame of the graphics, a string of 128 bits for each row;
        # what lcd show sent, empty before the first show.
        variable frame [lrepeat 64 [string repeat 0 128]]
        variable shown {}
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

    # The 4 text lines of the display, with no spaces at the end.
    proc lcdLines {} {
        variable lcd
        lmap l $lcd {string trimright $l}
    }

    # A character on the display at the place, as the ST7920 does: a
    # character past column 15 is dropped, and a newline goes to the
    # start of the next row.
    proc lcdPut {text} {
        variable lcd
        variable lcd_row
        variable lcd_col
        foreach c [split $text ""] {
            if {$c eq "\n"} {
                set lcd_row [expr {($lcd_row + 1) % 4}]
                set lcd_col 0
                lcdGoto $lcd_row 0
            } elseif {$lcd_col < 16} {
                lset lcd $lcd_row [string replace [lindex $lcd $lcd_row] $lcd_col $lcd_col $c]
                incr lcd_col
            }
        }
    }

    proc lcdGoto {row col} {
        variable lcd_row $row
        variable lcd_col $col
        # The ST7920 addresses 2 characters: an odd column writes a space
        # before it.
        if {$col % 2} {
            variable lcd
            lset lcd $row [string replace [lindex $lcd $row] $col-1 $col-1 " "]
        }
    }

    # The pixels that lcd show sent: 32 hex digits for each of the 64
    # rows, or an empty list before the first show.
    proc pixels {} {
        variable shown
        lmap row $shown {binary encode hex [binary format B128 $row]}
    }

    proc pixel {x y on} {
        variable frame
        lset frame $y [string replace [lindex $frame $y] $x $x [expr {$on ? 1 : 0}]]
    }

    proc xy {x y} {
        if {![string is entier -strict $x] || ![string is entier -strict $y]} {
            error "expected integer but got \"$x $y\""
        }
        if {$x < 0 || $x > 127 || $y < 0 || $y > 63} {
            error "no such pixel on the display: x 0 to 127, y 0 to 63"
        }
    }

    namespace export reset board input drive setAdc outputs lcdLines pixels
    namespace ensemble create -map {
        reset reset board board input input drive drive adc setAdc outputs outputs lcd lcdLines pixels pixels
    }
    reset
}

# The commands of the board, for namespace import ztcl::board::*. The
# fixed array keeps its full name: a short array is the array of Tcl.
namespace eval ::ztcl::board {
    namespace export claim pin adc uart eeprom lcd
}

proc ::ztcl::board::array {name size {type int}} {
    if {$type ni {int double}} {error "the type of an array is int or double"}
    upvar #0 $name a
    set zero [expr {$type eq "int" ? 0 : 0.0}]
    for {set i 0} {$i < $size} {incr i} {set a($i) $zero}
    return
}

# The display of the board: ztcl::board::lcd clear, ztcl::board::lcd goto ROW COL, and
# puts lcd TEXT.
proc ::ztcl::avr::fake::lcdCheck {} {
    variable info
    if {"lcd" ni [dict values [dict get $info groups]]} {
        error "[dict get $info name] has no display: ztcl::board::lcd and puts lcd need a board with one, such as cr10v3"
    }
}

proc ::ztcl::board::lcd {sub args} {
    ::ztcl::avr::fake::lcdCheck
    switch -- $sub {
        clear {
            if {[llength $args]} {error "usage: ztcl::board::lcd clear"}
            set ::ztcl::avr::fake::lcd [lrepeat 4 [string repeat " " 16]]
            ::ztcl::avr::fake::lcdGoto 0 0
        }
        goto {
            if {[llength $args] != 2} {error "usage: ztcl::board::lcd goto ROW COL"}
            lassign $args row col
            if {$row < 0 || $row > 3 || $col < 0 || $col > 15} {
                error "no such place on the display: row 0 to 3, column 0 to 15"
            }
            ::ztcl::avr::fake::lcdGoto $row $col
        }
        pixel {
            if {[llength $args] != 3} {error "usage: ztcl::board::lcd pixel X Y ON"}
            lassign $args x y on
            ::ztcl::avr::fake::xy $x $y
            ::ztcl::avr::fake::pixel $x $y $on
        }
        line {
            if {[llength $args] != 5} {error "usage: ztcl::board::lcd line X0 Y0 X1 Y1 ON"}
            lassign $args x0 y0 x1 y1 on
            ::ztcl::avr::fake::xy $x0 $y0
            ::ztcl::avr::fake::xy $x1 $y1
            # The line of Bresenham, as the chip draws it.
            set dx [expr {abs($x1 - $x0)}]
            set sx [expr {$x0 < $x1 ? 1 : -1}]
            set dy [expr {-abs($y1 - $y0)}]
            set sy [expr {$y0 < $y1 ? 1 : -1}]
            set err [expr {$dx + $dy}]
            while 1 {
                ::ztcl::avr::fake::pixel $x0 $y0 $on
                if {$x0 == $x1 && $y0 == $y1} break
                set e2 [expr {2 * $err}]
                if {$e2 >= $dy} {incr err $dy; incr x0 $sx}
                if {$e2 <= $dx} {incr err $dx; incr y0 $sy}
            }
        }
        fill {
            if {[llength $args] != 1} {error "usage: ztcl::board::lcd fill ON"}
            set ::ztcl::avr::fake::frame [lrepeat 64 [string repeat [expr {[lindex $args 0] ? 1 : 0}] 128]]
        }
        show {
            if {[llength $args]} {error "usage: ztcl::board::lcd show"}
            set ::ztcl::avr::fake::shown $::ztcl::avr::fake::frame
            # The graphics RAM and the text share the address of the
            # chip: the text place goes to row 0, column 0.
            ::ztcl::avr::fake::lcdGoto 0 0
        }
        default {error "usage: ztcl::board::lcd clear|goto|pixel|line|fill|show ..."}
    }
    return
}

# puts lcd TEXT writes on the display; each other puts goes on.
if {[info commands ::ztcl::avr::fake::puts] eq ""} {
    rename ::puts ::ztcl::avr::fake::puts
    proc ::puts {args} {
        set nl [expr {[lindex $args 0] ne "-nonewline"}]
        set rest [expr {$nl ? $args : [lrange $args 1 end]}]
        if {[llength $rest] == 2 && [lindex $rest 0] eq "lcd"} {
            ::ztcl::avr::fake::lcdCheck
            ::ztcl::avr::fake::lcdPut [lindex $rest 1][expr {$nl ? "\n" : ""}]
            return
        }
        tailcall ::ztcl::avr::fake::puts {*}$args
    }
}

# Frees the reserved pins of GROUP on the board, such as stepper.
proc ::ztcl::board::claim {group} {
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

proc ::ztcl::board::pin {sub pin args} {
    upvar #0 ::ztcl::avr::fake::mode mode ::ztcl::avr::fake::level level ::ztcl::avr::fake::drive drive
    switch -- $sub {
        mode {
            ::ztcl::avr::fake::checkPin $pin 1
            set m [lindex $args 0]
            if {[llength $args] != 1 || $m ni {in out pullup}} {error "usage: ztcl::board::pin mode PIN in|out|pullup"}
            set mode($pin) $m
            if {$m ne "out"} {set level($pin) [expr {$m eq "pullup"}]}
        }
        write {
            ::ztcl::avr::fake::checkPin $pin 1
            if {[llength $args] != 1} {error "usage: ztcl::board::pin write PIN 0|1"}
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
        default {error "usage: ztcl::board::pin mode|write|read|toggle PIN ..."}
    }
    return
}

proc ::ztcl::board::adc {channel} {
    upvar #0 ::ztcl::avr::fake::adc adc ::ztcl::avr::fake::info info
    if {$channel < 0 || $channel >= [dict get $info analog]} {error "no such ADC channel: $channel"}
    expr {[info exists adc($channel)] ? $adc($channel) : 0}
}

# `clock milliseconds` is the clock of the fake board, from 0 at the
# start, as on the chip. Each other form of clock goes to the clock of
# the interpreter, when it has one.
if {[info commands ::ztcl::avr::fake::clock] eq ""} {
    if {[info commands ::clock] ne ""} {rename ::clock ::ztcl::avr::fake::clock}
    proc ::clock {args} {
        if {$args eq "milliseconds"} {return $::ztcl::avr::fake::now}
        if {[info commands ::ztcl::avr::fake::clock] eq ""} {
            error "clock of the fake board has only clock milliseconds: the other forms need the capability clock"
        }
        return [::ztcl::avr::fake::clock {*}$args]
    }
}

# `after MS` waits on the clock of the fake board, as on the chip. Each
# other form of after goes to the after of the interpreter, when it has
# one.
if {[info commands ::ztcl::avr::fake::after] eq ""} {
    if {[info commands ::after] ne ""} {rename ::after ::ztcl::avr::fake::after}
    proc ::after {args} {
        if {[llength $args] == 1 && [string is integer -strict [lindex $args 0]]} {
            set ms [lindex $args 0]
            if {$ms > 0} {incr ::ztcl::avr::fake::now $ms}
            return
        }
        if {[info commands ::ztcl::avr::fake::after] eq ""} {
            error "after of the fake board takes only MS: the other forms need the capability event"
        }
        return [::ztcl::avr::fake::after {*}$args]
    }
}

proc ::ztcl::board::uart {sub args} {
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
        default {error "usage: ztcl::board::uart read|write ..."}
    }
    return
}

proc ::ztcl::board::eeprom {sub addr args} {
    upvar #0 ::ztcl::avr::fake::eeprom mem ::ztcl::avr::fake::info info
    if {$addr < 0 || $addr >= [dict get $info eeprom]} {error "EEPROM address out of range: $addr"}
    switch -- $sub {
        read {return [expr {[info exists mem($addr)] ? $mem($addr) : 255}]}
        write {set mem($addr) [expr {[lindex $args 0] & 255}]}
        default {error "usage: ztcl::board::eeprom read|write ADDR ..."}
    }
    return
}

