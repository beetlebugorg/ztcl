# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A stepper on the Y axis of the CR-10 V3: one turn forward, back to 0,
# then a half turn at a time, and the place after each move on the
# serial port.

namespace import ztcl::board::*

# The Y driver of the board, 3200 microsteps a turn. -speed is the top
# speed in steps a second, -accel the speed-up and the slow-down in steps
# a second a second. The driver turns off 1 s after the last step.
stepper y -axis y -speed 4000 -accel 16000 -idle-off 1000

# Waits for the end of a move, then prints the place.
proc done {} {
    while {[y busy]} {}
    puts "at [y position]"
}

# moveto goes to a place, counted from the start.
y moveto 3200
done
y moveto 0
done

# move goes by a count of steps from the target of now.
for {set i 0} {$i < 4} {incr i} {
    y move 1600
    done
}
y moveto 0
done
