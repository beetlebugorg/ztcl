# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A first program for the board of the CR-10 V3: prints on the serial port
# at 115200 baud, beeps, and prints the endstops each second.
#
#   ztcl avr build examples/avr/cr10v3-hello.tcl -board cr10v3 -o hello.hex
#
# The pins come from the RAMPS pin map of Marlin. Check them on the board.

namespace import ztcl::board::*

set beeper 37
set x_min 3
set y_min 14
set z_min 18

proc beep {pin ms} {
    pin write $pin 1
    after $ms
    pin write $pin 0
}

pin mode $beeper out
pin mode $x_min pullup
pin mode $y_min pullup
pin mode $z_min pullup

puts "hello from ztcl"
beep $beeper 100

for {set i 0} {$i < 10} {incr i} {
    puts -nonewline "x "
    puts -nonewline [pin read $x_min]
    puts -nonewline " y "
    puts -nonewline [pin read $y_min]
    puts -nonewline " z "
    puts [pin read $z_min]
    after 1000
}
puts done
