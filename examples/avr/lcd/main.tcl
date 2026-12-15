# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Text and drawing on the 128 x 64 display of the CR-10 V3: a frame, a
# title, a gauge with a needle, and a count that changes. Each draw goes
# to a frame in memory; lcd show sends the rows that changed.

namespace import ztcl::board::*

# The frame and the title, drawn once.
lcd rect 0 0 128 64
lcd text 4 3 "ztcl on the board"
lcd line 0 12 127 12 1

# The gauge: a circle, an arc of ticks, and a filled hub.
lcd circle 32 40 20
lcd arc 32 40 17 0 180
lcd circle 32 40 2 -fill

# The needle for a value from 0 to 16 over the half circle: x and y of
# its end, 15 pixels from the hub.
set nx [list 15 15 14 12 11 8 6 3 0 -3 -6 -8 -11 -12 -14 -15 -15]
set ny [list 0 -3 -6 -8 -11 -12 -14 -15 -15 -15 -14 -12 -11 -8 -6 -3 0]

set x 32
set y 40
for {set v 0} {$v <= 16} {incr v} {
    # Clears the last needle and draws the hub again over it. The new
    # needle goes the other way for x: 0 is at the left.
    lcd line 32 40 $x $y 0
    lcd circle 32 40 2 -fill
    set x [expr {32 - [lindex $nx $v]}]
    set y [expr {40 + [lindex $ny $v]}]
    lcd line 32 40 $x $y 1
    # The value in the big font, on a cleared box.
    lcd rect 64 24 60 20 -fill
    lcd invert 64 24 60 20
    lcd text 66 26 "$v" -font big
    lcd show
    after 200
}
lcd invert 1 1 126 11
lcd show
