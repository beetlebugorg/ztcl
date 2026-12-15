# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The knob of the CR-10 V3 display turns the Y stepper: each click of the
# knob is 1/20 of a turn of the motor. A press of the knob makes the
# place of now the zero.

namespace import ztcl::board::*

# 3200 microsteps a turn of the motor, and 20 clicks a turn of the knob.
set steps_per_click [expr {3200 / 20}]

stepper y -axis y -speed 8000 -accel 40000 -idle-off 2000
# The knob of the display: its two lines and its button.
encoder knob -a 33 -b 31 -button 35

set zero 0
set last 0
while 1 {
    # The motor follows the knob. A new target in the middle of a move
    # bends the move with no stop.
    set clicks [expr {[knob count] - $zero}]
    if {$clicks != $last} {
        y moveto [expr {$clicks * $steps_per_click}]
        puts "clicks $clicks"
        set last $clicks
    }
    if {[knob pressed]} {
        while {[y busy]} {}
        y zero
        set zero [knob count]
        set last 0
        puts "zero"
    }
}
