# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The knob of the CR-10 V3 turns the Y stepper: a turn of the knob is a
# turn of the motor. The display shows the place of the motor as a
# number and a needle on a dial, and the state of the X endstop. A press
# of the knob makes the place of now the zero.
#
#   ztcl build                  writes build/dial.hex
#   ztcl firmware               builds and uploads it
#   ztcl avr run main.tcl -board cr10v3 -lcd -max-cycles 20000000
#
# The motor and the knob run in the background, from the interrupt of a
# timer: no click is lost while the display redraws, and the motor keeps
# its speed. The pins are those of the Creality board v2.5.2.

namespace import ztcl::board::*

# 3200 microsteps a turn of the motor, and the clicks of a turn of the
# knob. The display shows the clicks as "Y N": turn the knob one turn
# from 0 and read N, as knobs differ.
set steps_per_turn 3200
set clicks_per_turn 24

# A turn of the knob to the right turns the motor the way the owner's
# board shows as right, with the dir pin of -axis y as it is. The driver
# turns off 2 s after the last step.
stepper y -axis y -invert-dir 0 -speed 8000 -accel 40000 -idle-off 2000
encoder knob -a 33 -b 31 -button 35

set x_min 3
pin mode $x_min pullup

set zero 0
set shown -1
set shown_x -1
# The 16 directions of the needle, 24 pixels long: x and y.
set dx [list 0 9 17 22 24 22 17 9 0 -9 -17 -22 -24 -22 -17 -9]
set dy [list -24 -22 -17 -9 0 9 17 22 24 22 17 9 0 -9 -17 -22]

proc draw {clicks} {
    global dx dy shown
    # The dial: a circle of 16 marks, and a needle that turns a mark a
    # click.
    lcd fill 0
    for {set i 0} {$i < 16} {incr i} {
        set x [expr {96 + [lindex $dx $i] * 28 / 24}]
        set y [expr {32 + [lindex $dy $i] * 28 / 24}]
        lcd pixel $x $y 1
    }
    set i [expr {$clicks % 16}]
    lcd line 96 32 [expr {96 + [lindex $dx $i]}] [expr {32 + [lindex $dy $i]}] 1
    lcd show
    lcd goto 0 0
    puts -nonewline lcd "ztcl dial"
    lcd goto 1 0
    puts -nonewline lcd "Y $clicks    "
    set shown $clicks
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
    if {[knob pressed]} {
        set zero [knob count]
        y zero
    }
    set clicks [expr {[knob count] - $zero}]
    # The motor follows the knob; a new target bends the move with no stop.
    y moveto [expr {$clicks * $steps_per_turn / $clicks_per_turn}]
    if {$clicks != $shown} {
        draw $clicks
        # The text place moved with the graphics.
        draw_x [pin read $x_min]
    }
    set x [pin read $x_min]
    if {$x != $shown_x} { draw_x $x }
}
