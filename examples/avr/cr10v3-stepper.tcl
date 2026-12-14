# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Drives the X stepper of the CR-10 V3 from the serial port, at 115200
# baud. Send one letter:
#
#   h   home: move toward the X endstop until it closes
#   f   move 200 steps (one turn of the motor) away from the endstop
#   b   move 200 steps back toward the endstop
#   o   turn the driver off, so the motor turns free by hand
#   q   end the program
#
#   ztcl avr run examples/avr/cr10v3-stepper.tcl -board cr10v3 -in hfboq -drive 3=1
#   ztcl avr build examples/avr/cr10v3-stepper.tcl -board cr10v3 -o stepper.hex
#
# The pins come from the RAMPS pin map of Marlin. Check them on the board.
# The heaters stay off: no script can claim them.

avr::claim stepper

set step 54
set dir 55
set enable 38
set x_min 3

# The endstop of the CR-10 is closed at 1 when the carriage presses it.
set closed 1

proc pulses {count} {
    global step
    for {set i 0} {$i < $count} {incr i} {
        avr::pin write $step 1
        after 1
        avr::pin write $step 0
        after 1
    }
}

proc driver {on} {
    global enable
    # The enable of the driver is active low.
    avr::pin write $enable [expr {!$on}]
}

proc home {} {
    global dir x_min closed
    driver 1
    avr::pin write $dir 0
    set n 0
    while {[avr::pin read $x_min] != $closed} {
        pulses 1
        incr n
        if {$n > 20000} {
            puts "home: no endstop after $n steps"
            return 0
        }
    }
    puts "home after $n steps"
    return 1
}

proc move {steps} {
    global dir
    driver 1
    if {$steps < 0} {
        avr::pin write $dir 0
        pulses [expr {-$steps}]
    } else {
        avr::pin write $dir 1
        pulses $steps
    }
    puts "moved $steps"
}

avr::pin mode $step out
avr::pin mode $dir out
avr::pin mode $enable out
avr::pin mode $x_min pullup
driver 0

puts "stepper ready: h f b o"
while 1 {
    # avr::uart read gives -1 while no byte has come.
    set c [avr::uart read]
    if {$c < 0} {
        after 10
        continue
    }
    switch -- [format %c $c] {
        h { home }
        f { move 200 }
        b { move -200 }
        o {
            driver 0
            puts "driver off"
        }
        q { break }
        default { puts "send h, f, b, or o" }
    }
}
puts done
