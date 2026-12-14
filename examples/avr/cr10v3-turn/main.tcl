# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Measures the steps of a turn of the Y motor and the clicks of a turn
# of the knob of the CR-10 V3.
#
# The motor: put a mark on the shaft. Each press of the knob moves the
# motor $steps_per_turn steps, slowly. After 10 presses the mark must be
# where it started: a mark that is off shows that the steps of a turn
# differ, by 1/10 of the error at the mark.
#
# The knob: turn it one turn, from a click to the same click, and read
# "knob N" on the display: N is the clicks of a turn.
#
#   ztcl build && ztcl firmware

namespace import ztcl::board::*

set steps_per_turn 3200

stepper y -axis y -invert-dir 1 -speed 1600 -accel 3200
encoder knob -a 33 -b 31 -button 35

lcd clear
puts lcd "turn test"
set turns 0
set shown -1
while 1 {
    # Each press adds a turn to the target, also during a move: a press
    # is read once, so it must not be dropped.
    if {[knob pressed]} {
        y move $steps_per_turn
        incr turns
    }
    set n [knob count]
    if {$n != $shown} {
        lcd goto 1 0
        puts -nonewline lcd "knob $n      "
        set shown $n
    }
    if {![y busy]} {
        lcd goto 2 0
        puts -nonewline lcd "turns $turns     "
        lcd goto 3 0
        puts -nonewline lcd "steps [y position]     "
    }
}
