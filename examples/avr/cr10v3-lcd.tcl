# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes on the stock display of the CR-10 V3: a title, the states of the
# endstops, and a counter, five times a second.
#
#   ztcl avr build examples/avr/cr10v3-lcd.tcl -board cr10v3 -o lcd.hex
#   ztcl avr run examples/avr/cr10v3-lcd.tcl -board cr10v3 -lcd -max-cycles 20000000
#
# The display is an ST7920 with 4 rows of 16 characters. puts lcd writes
# at the place of the last write, and lcd goto ROW COL moves it.

namespace import ztcl::board::*

set x_min 3
set y_min 14
set z_min 18
foreach pin [list $x_min $y_min $z_min] { pin mode $pin pullup }

proc state {pin} {
    # The endstop of the CR-10 is closed at 1.
    if {[pin read $pin]} { return 1 }
    return 0
}

lcd clear
puts lcd "hello from ztcl"
puts lcd "endstops x y z"
puts "the display is on"

set count 0
while 1 {
    lcd goto 2 0
    puts -nonewline lcd "         [state $x_min] [state $y_min] [state $z_min]"
    lcd goto 3 0
    puts -nonewline lcd "count $count   "
    incr count
    after 200
}
