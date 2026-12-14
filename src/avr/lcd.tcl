# The drawing commands of the display of an AVR board, in the subset of
# Tcl: `lcd rect`, `lcd circle`, `lcd arc`, and `lcd invert` call these
# procs, and the compiler builds only the procs that a script calls. The
# fake board runs the same text, so the two draw the same pixels.
#
# Each proc draws in the frame with `<lcd> plot X Y ON`, which leaves out
# a pixel outside the display, and reads it with `<lcd> get X Y`, 0
# outside. A loop over a row or a column keeps to the display.
#
# The circle is the midpoint circle: from the point (r, 0), each step
# up moves y by 1, and x by 1 when the error says the point left the
# circle; the 8 mirrors of each point give the circle. An arc keeps the
# points of the circle between its two directions, with the angles of
# the canvas of Tk: 0 at 3 o'clock, positive counterclockwise. A point P
# is after the start S when the cross product S x P is not negative, and
# before the end E when P x E is not negative. An arc of more than 180
# degrees keeps each point that is not in the arc from E to S. The sine
# is the formula of Bhaskara, times 1024, within 0.2 percent.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

# A row of pixels from x1 to x2, on the display only.
proc lcd:hline {x1 x2 y} {
    if {$y >= 0 && $y <= 63} {
        set a [expr {max($x1, 0)}]
        set b [expr {min($x2, 127)}]
        for {set i $a} {$i <= $b} {incr i} {
            <lcd> plot $i $y 1
        }
    }
}

proc lcd:vline {x y1 y2} {
    if {$x >= 0 && $x <= 127} {
        set a [expr {max($y1, 0)}]
        set b [expr {min($y2, 63)}]
        for {set j $a} {$j <= $b} {incr j} {
            <lcd> plot $x $j 1
        }
    }
}

proc lcd:rect {x y w h} {
    if {$w > 0 && $h > 0} {
        set x2 [expr {$x + $w - 1}]
        set y2 [expr {$y + $h - 1}]
        lcd:hline $x $x2 $y
        lcd:hline $x $x2 $y2
        lcd:vline $x $y $y2
        lcd:vline $x2 $y $y2
    }
}

proc lcd:rectfill {x y w h} {
    if {$w > 0 && $h > 0} {
        set y2 [expr {min($y + $h - 1, 63)}]
        for {set j [expr {max($y, 0)}]} {$j <= $y2} {incr j} {
            lcd:hline $x [expr {$x + $w - 1}] $j
        }
    }
}

proc lcd:circle {cx cy r} {
    if {$r >= 0} {
        set x $r
        set y 0
        set err [expr {1 - $r}]
        while {$x >= $y} {
            <lcd> plot [expr {$cx + $x}] [expr {$cy + $y}] 1
            <lcd> plot [expr {$cx - $x}] [expr {$cy + $y}] 1
            <lcd> plot [expr {$cx + $x}] [expr {$cy - $y}] 1
            <lcd> plot [expr {$cx - $x}] [expr {$cy - $y}] 1
            <lcd> plot [expr {$cx + $y}] [expr {$cy + $x}] 1
            <lcd> plot [expr {$cx - $y}] [expr {$cy + $x}] 1
            <lcd> plot [expr {$cx + $y}] [expr {$cy - $x}] 1
            <lcd> plot [expr {$cx - $y}] [expr {$cy - $x}] 1
            incr y
            if {$err < 0} {
                incr err [expr {2 * $y + 1}]
            } else {
                incr x -1
                incr err [expr {2 * ($y - $x) + 1}]
            }
        }
    }
}

proc lcd:circlefill {cx cy r} {
    if {$r >= 0} {
        set x $r
        set y 0
        set err [expr {1 - $r}]
        while {$x >= $y} {
            lcd:hline [expr {$cx - $x}] [expr {$cx + $x}] [expr {$cy + $y}]
            lcd:hline [expr {$cx - $x}] [expr {$cx + $x}] [expr {$cy - $y}]
            lcd:hline [expr {$cx - $y}] [expr {$cx + $y}] [expr {$cy + $x}]
            lcd:hline [expr {$cx - $y}] [expr {$cx + $y}] [expr {$cy - $x}]
            incr y
            if {$err < 0} {
                incr err [expr {2 * $y + 1}]
            } else {
                incr x -1
                incr err [expr {2 * ($y - $x) + 1}]
            }
        }
    }
}

# The sine of d degrees, times 1024.
proc lcd:sin {d} {
    set d [expr {$d % 360}]
    set s 1
    if {$d >= 180} {
        set d [expr {$d - 180}]
        set s -1
    }
    set p [expr {$d * (180 - $d)}]
    return [expr {$s * (4 * $p * 1024 / (40500 - $p))}]
}

# A point of the circle, dx right and dy up from the center, when it is
# in the arc from (sx, sy) to (ex, ey).
proc lcd:arcpt {cx cy dx dy sx sy ex ey big} {
    set cs [expr {$sx * $dy - $sy * $dx}]
    set ce [expr {$dx * $ey - $dy * $ex}]
    set in 0
    if {$big} {
        if {$cs >= 0 || $ce >= 0} {set in 1}
    } elseif {$cs >= 0 && $ce >= 0} {
        set in 1
    }
    if {$in} {
        <lcd> plot [expr {$cx + $dx}] [expr {$cy - $dy}] 1
    }
}

proc lcd:arc {cx cy r start extent} {
    if {$extent < 0} {
        set start [expr {$start + $extent}]
        set extent [expr {-$extent}]
    }
    if {$extent >= 360} {
        lcd:circle $cx $cy $r
    } elseif {$extent > 0 && $r >= 0} {
        set sx [lcd:sin [expr {$start + 90}]]
        set sy [lcd:sin $start]
        set ex [lcd:sin [expr {$start + $extent + 90}]]
        set ey [lcd:sin [expr {$start + $extent}]]
        set big [expr {$extent > 180}]
        set x $r
        set y 0
        set err [expr {1 - $r}]
        while {$x >= $y} {
            lcd:arcpt $cx $cy $x $y $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy [expr {-$x}] $y $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy $x [expr {-$y}] $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy [expr {-$x}] [expr {-$y}] $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy $y $x $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy [expr {-$y}] $x $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy $y [expr {-$x}] $sx $sy $ex $ey $big
            lcd:arcpt $cx $cy [expr {-$y}] [expr {-$x}] $sx $sy $ex $ey $big
            incr y
            if {$err < 0} {
                incr err [expr {2 * $y + 1}]
            } else {
                incr x -1
                incr err [expr {2 * ($y - $x) + 1}]
            }
        }
    }
}

# Each pixel of the box changes: on to off and off to on.
proc lcd:invert {x y w h} {
    set x2 [expr {min($x + $w - 1, 127)}]
    set y2 [expr {min($y + $h - 1, 63)}]
    for {set j [expr {max($y, 0)}]} {$j <= $y2} {incr j} {
        for {set i [expr {max($x, 0)}]} {$i <= $x2} {incr i} {
            <lcd> plot $i $j [expr {![<lcd> get $i $j]}]
        }
    }
}
