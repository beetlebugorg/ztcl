# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The knob of the CR-10 V3 turns the Y stepper. The display shows the
# place of the motor as a number and a needle on a dial, and the state of the X
# endstop. A press of the knob makes the place of now the zero.
#
#   ztcl build                  writes build/dial.hex
#   ztcl firmware               builds and uploads it
#   ztcl avr run main.tcl -board cr10v3 -lcd -max-cycles 20000000
#
# The pins of the knob and the display are those of the Creality board
# v2.5.2. The stepper pins come from the RAMPS map of Marlin: check them.

namespace import ztcl::board::*

claim stepper

# The Y stepper.
set step 60
set dir 61
set enable 56
# The knob: the two lines of the encoder and its button, low when pressed.
set en1 33
set en2 31
set button 35
set x_min 3

# The steps of the motor for one click of the knob: 3200 microsteps a
# turn, and 24 clicks a turn of the knob.
set per_click 133

foreach p [list $en1 $en2 $button $x_min] { pin mode $p pullup }
pin mode $step out
pin mode $dir out
pin mode $enable out
# The enable of the driver is active low.
pin write $enable 0

set place 0
set target 0
set zero 0
set last_a [pin read $en1]
set last_button 1
set shown -1
set shown_x -1
# The 16 directions of the needle, 24 pixels long: x and y.
set dx [list 0 9 17 22 24 22 17 9 0 -9 -17 -22 -24 -22 -17 -9]
set dy [list -24 -22 -17 -9 0 9 17 22 24 22 17 9 0 -9 -17 -22]

proc draw {} {
    global place zero per_click shown dx dy
    set n [expr {($place - $zero) / $per_click}]
    # The dial: a circle of 16 marks, and a needle that turns a mark a
    # click.
    lcd fill 0
    for {set i 0} {$i < 16} {incr i} {
        set x [expr {96 + [lindex $dx $i] * 28 / 24}]
        set y [expr {32 + [lindex $dy $i] * 28 / 24}]
        lcd pixel $x $y 1
    }
    set i [expr {$n % 16}]
    lcd line 96 32 [expr {96 + [lindex $dx $i]}] [expr {32 + [lindex $dy $i]}] 1
    lcd show
    lcd goto 0 0
    puts -nonewline lcd "ztcl dial"
    lcd goto 1 0
    puts -nonewline lcd "Y [expr {$place - $zero}]    "
    set shown $place
}

proc draw_x {state} {
    global shown_x
    lcd goto 3 0
    if {$state} {
        puts -nonewline lcd "X switch closed "
    } else {
        puts -nonewline lcd "X switch open   "
    }
    set shown_x $state
}

lcd clear
puts "dial: turn the knob"

while 1 {
    # The encoder: at each fall of EN1, EN2 gives the way of the turn.
    set a [pin read $en1]
    if {$a != $last_a} {
        if {!$a} {
            if {[pin read $en2]} {
                incr target $per_click
            } else {
                incr target [expr {-$per_click}]
            }
        }
        set last_a $a
    }
    set b [pin read $button]
    if {!$b && $last_button} {
        set zero $place
        set shown -1
    }
    set last_button $b

    # One step toward the target at each pass, so the knob stays live.
    if {$place != $target} {
        # This motor turns forward with the dir pin at 0.
        if {$place < $target} {
            pin write $dir 0
            incr place
        } else {
            pin write $dir 1
            incr place -1
        }
        pin write $step 1
        after 1
        pin write $step 0
    } elseif {$place != $shown} {
        draw
    }
    set x [pin read $x_min]
    if {$x != $shown_x || $shown == -1} { draw_x $x }
}
