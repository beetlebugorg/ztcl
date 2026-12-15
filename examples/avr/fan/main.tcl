# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The part fan of the CR-10 V3: off, then up to full speed in steps,
# then back to a low speed. The fan pin is a PWM output of a timer, so
# the speed holds while the script does other work.

namespace import ztcl::board::*

# The fans are reserved on this board; the script frees them.
claim fan

# Pin 9 drives the part fan. The duty is 0 (off) to 255 (full). The pin
# is a number in the script, so the compiler knows its timer.
pwm 9 0
puts "fan off"
after 1000

# A fan can need a high duty to start, so the first step is full.
pwm 9 255
after 300
foreach duty {64 128 192 255} {
    pwm 9 $duty
    puts "fan $duty"
    after 1000
}

pwm 9 96
puts "fan low"
