# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Homes the X axis of the CR-10 V3 to its endstop. The switch is read
# while the motor moves toward it; then the motor backs off and comes
# back one step at a time, so the zero is the first step where the
# switch closes, at any speed of the first approach.

namespace import ztcl::board::*

stepper x -axis x -speed 3000 -accel 12000

# The X endstop: a switch from the pin to ground, so the pin reads 1
# while the switch is open and 0 while it is pressed.
set endstop 3
pin mode $endstop pullup

proc pressed {} {
    global endstop
    return [expr {[pin read $endstop] == 0}]
}

# One step and its end.
proc step {n} {
    x move $n
    while {[x busy]} {}
}

# 1. Fast toward the switch: a long move, stopped once the switch
#    closes. The stop slows down, so the motor ends a little past it.
x move -100000
while {![pressed]} {}
x stop
while {[x busy]} {}

# 2. Back off until the switch opens, then 20 steps more.
while {[pressed]} {step 1}
step 20

# 3. Slow toward the switch, a step at a time.
while {![pressed]} {step -1}
x zero
puts "homed: the switch closes at x 0"

# Away from the switch, to show the zero.
x moveto 1600
while {[x busy]} {}
puts "x [x position]"
