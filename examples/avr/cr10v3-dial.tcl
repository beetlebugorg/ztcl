# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The CR-10 V3 dial demo: the knob turns a dial on the LCD and turns the
# Y stepper with the needle: 3200 microsteps for each turn of the motor. The LCD shows the count of the knob
# and the X endstop switch.
# Pins of the Creality v2.5.2 board: LCD CS 16, SID 17, SCLK 23;
# encoder 33 and 31, button 35; X endstop 3.
set cs 16
set sid 17
set sck 23
set ena 33
set enb 31
set btn 35
set xsw 3
# The Y stepper: 80 steps for each mm; the enable is active low.
set ystep 60
set ydir 61
set yen 56
avr::claim stepper
set pos 0
set last 0
set on 0
set burst 0
set ring {46 24 46 25 46 26 46 27 46 28 46 29 45 29 45 30 45 31 45 32 44 32 44 33 44 34 43 34 43 35 43 36 42 36 42 37 41 38 40 39 40 40 39 40 38 41 37 42 36 42 36 43 35 43 34 43 34 44 33 44 32 44 32 45 31 45 30 45 29 45 29 46 28 46 27 46 26 46 25 46 24 46 23 46 22 46 21 46 20 46 19 46 19 45 18 45 17 45 16 45 16 44 15 44 14 44 14 43 13 43 12 43 12 42 11 42 10 41 9 40 8 40 8 39 7 38 6 37 6 36 5 36 5 35 5 34 4 34 4 33 4 32 3 32 3 31 3 30 3 29 2 29 2 28 2 27 2 26 2 25 2 24 2 23 2 22 2 21 2 20 2 19 3 19 3 18 3 17 3 16 4 16 4 15 4 14 5 14 5 13 5 12 6 12 6 11 7 10 8 9 8 8 9 8 10 7 11 6 12 6 12 5 13 5 14 5 14 4 15 4 16 4 16 3 17 3 18 3 19 3 19 2 20 2 21 2 22 2 23 2 24 2 25 2 26 2 27 2 28 2 29 2 29 3 30 3 31 3 32 3 32 4 33 4 34 4 34 5 35 5 36 5 36 6 37 6 38 7 39 8 40 8 40 9 41 10 42 11 42 12 43 12 43 13 43 14 44 14 44 15 44 16 45 16 45 17 45 18 45 19 46 19 46 20 46 21 46 22 46 23 42 24 43 24 44 24 45 24 40 33 41 34 42 34 33 40 34 40 34 41 35 42 24 42 24 43 24 44 24 45 15 40 14 41 14 42 8 33 8 34 7 34 6 35 6 24 5 24 4 24 3 24 8 15 7 14 6 14 15 8 14 8 14 7 13 6 24 6 24 5 24 4 24 3 33 8 34 7 34 6 40 15 40 14 41 14 42 13}
set nx {0 4 8 11 14 15 16 15 14 11 8 4 0 -4 -8 -11 -14 -15 -16 -15 -14 -11 -8 -4}
set ny {-16 -15 -14 -11 -8 -4 0 4 8 11 14 15 16 15 14 11 8 4 0 -4 -8 -11 -14 -15}

avr::pin mode $cs out
avr::pin mode $ystep out
avr::pin mode $ydir out
avr::pin mode $yen out
avr::pin write $yen 1
avr::pin write $ystep 0
avr::pin mode $sid out
avr::pin mode $sck out
avr::pin mode $ena pullup
avr::pin mode $enb pullup
avr::pin mode $btn pullup
avr::pin mode $xsw pullup
avr::pin write $cs 0
avr::pin write $sck 0

proc bits {b} {
    global sid sck
    for {set i 7} {$i >= 0} {incr i -1} {
        avr::pin write $sid [expr {($b >> $i) & 1}]
        avr::pin write $sck 1
        avr::pin write $sck 0
    }
}
proc send {rs b} {
    global cs
    avr::pin write $cs 1
    if {$rs} { bits 250 } else { bits 248 }
    bits [expr {$b & 240}]
    bits [expr {($b << 4) & 240}]
    poll
    avr::pin write $cs 0
}
proc cmd {b} { send 0 $b }
proc ch {b} { send 1 $b }

# The dial: 48 x 48 pixels, 3 words of 16 pixels in each row.
avr::array bg 144
avr::array fb 144
avr::array old 144

proc dot {x y} {
    global fb
    if {$x < 0 || $x > 47 || $y < 0 || $y > 47} { return }
    set i [expr {$y * 3 + $x / 16}]
    set fb($i) [expr {$fb($i) | (1 << (15 - $x % 16))}]
}

# A line from the center to (x1, y1), two pixels wide.
proc needle {x1 y1} {
    set x0 24
    set y0 24
    set dx [expr {abs($x1 - $x0)}]
    set dy [expr {-abs($y1 - $y0)}]
    set sx [expr {$x0 < $x1 ? 1 : -1}]
    set sy [expr {$y0 < $y1 ? 1 : -1}]
    set e [expr {$dx + $dy}]
    while {1} {
        dot $x0 $y0
        dot [expr {$x0 + 1}] $y0
        dot $x0 [expr {$y0 + 1}]
        if {$x0 == $x1 && $y0 == $y1} { break }
        set e2 [expr {2 * $e}]
        if {$e2 >= $dy} { incr e $dy; incr x0 $sx }
        if {$e2 <= $dx} { incr e $dx; incr y0 $sy }
    }
}

# Graphics mode, and a clear of the whole graphics RAM.
proc gclear {} {
    cmd 52
    for {set y 0} {$y < 32} {incr y} {
        cmd [expr {128 + $y}]
        cmd 128
        for {set i 0} {$i < 32} {incr i} { ch 0 }
    }
    cmd 54
}

# Sends each row of the dial that changed. The dial is at rows 8 to 55,
# words 0 to 2; rows 32 and later are in the lower half, at word 8.
proc push {} {
    global fb old
    cmd 54
    for {set r 0} {$r < 48} {incr r} {
        set i [expr {$r * 3}]
        set j [expr {$i + 1}]
        set k [expr {$i + 2}]
        if {$fb($i) == $old($i) && $fb($j) == $old($j) && $fb($k) == $old($k)} { continue }
        set y [expr {$r + 8}]
        if {$y < 32} {
            cmd [expr {128 + $y}]
            cmd 128
        } else {
            cmd [expr {128 + $y - 32}]
            cmd 136
        }
        ch [expr {$fb($i) >> 8}]
        ch [expr {$fb($i) & 255}]
        ch [expr {$fb($j) >> 8}]
        ch [expr {$fb($j) & 255}]
        ch [expr {$fb($k) >> 8}]
        ch [expr {$fb($k) & 255}]
        set old($i) $fb($i)
        set old($j) $fb($j)
        set old($k) $fb($k)
        poll
    }
}

# Text: basic mode; the right half of each line has 8 characters.
set rows [list 132 148 140 156]
set knob [list 75 110 111 98]
set xs [list 88 32 115 119 105 116 99 104]
set op [list 32 32 111 112 101 110 32 32]
set cl [list 99 108 111 115 101 100 32 32]
set d [list 32 32 32 32 32 32 32 32]
proc at {row} {
    global rows
    cmd 48
    cmd [lindex $rows $row]
}
# The texts: a list of the subset is global, so each has its proc.
proc sayknob {} { global knob; foreach c $knob { ch $c } }
proc sayxs {} { global xs; foreach c $xs { ch $c } }
proc sayopen {} { global op; foreach c $op { ch $c } }
proc sayclosed {} { global cl; foreach c $cl { ch $c } }
proc number {n} {
    global d
    set neg [expr {$n < 0}]
    set v [expr {abs($n)}]
    for {set i 0} {$i < 8} {incr i} { lset d $i 32 }
    set i 7
    while {1} {
        lset d $i [expr {48 + $v % 10}]
        set v [expr {$v / 10}]
        incr i -1
        if {$v == 0 || $i < 1} { break }
    }
    if {$neg} { lset d $i 45 }
    foreach c $d { ch $c }
}

# The encoder: a step of the state of its two pins.
set ab 0
set sub 0
set count 0
set moves [list 0 -1 1 0 1 0 0 -1 -1 0 0 1 0 1 -1 0]
proc poll {} {
    global ena enb ab sub count moves
    set now [expr {([avr::pin read $ena] << 1) | [avr::pin read $enb]}]
    if {$now == $ab} { ymove; return }
    incr sub [lindex $moves [expr {$ab * 4 + $now}]]
    set ab $now
    if {$sub >= 4} { incr count; set sub 0 }
    if {$sub <= -4} { incr count -1; set sub 0 }
    if {$count > 100} { set count 100 }
    if {$count < -100} { set count -100 }
    ymove
}

proc draw {} {
    global bg fb count nx ny
    for {set i 0} {$i < 144} {incr i} { set fb($i) $bg($i) }
    set p [expr {$count % 24}]
    if {$p < 0} { incr p 24 }
    needle [expr {24 + [lindex $nx $p]}] [expr {24 + [lindex $ny $p]}]
    push
}

after 50
cmd 48
cmd 48
cmd 12
cmd 1
after 5
cmd 6
gclear
for {set i 0} {$i < 144} {incr i} {
    set fb($i) 0
    set old($i) 0
}
set n [llength $ring]
for {set i 0} {$i < $n} {incr i 2} {
    dot [lindex $ring $i] [lindex $ring [expr {$i + 1}]]
}
for {set i 0} {$i < 144} {incr i} { set bg($i) $fb($i) }
set ab [expr {([avr::pin read $ena] << 1) | [avr::pin read $enb]}]

set xs [list 88 32 115 119 105 116 99 104]
set op [list 32 32 111 112 101 110 32 32]
set cl [list 99 108 111 115 101 100 32 32]
at 0
sayknob
at 2
sayxs
puts "dial ready"

# The stepper moves one step for each pass of the loop, at most 6 each
# millisecond, toward 3200 * count / 24 steps. The driver turns off
# 2 seconds after the last step.
proc ymove {} {
    global count pos last on ystep ydir yen burst
    set target [expr {$count * 3200 / 24}]
    set now [avr::millis]
    if {$pos == $target} {
        if {$on && $now - $last > 2000} {
            avr::pin write $yen 1
            set on 0
        }
        return
    }
    if {$now == $last} {
        if {$burst >= 6} { return }
    } else {
        set burst 0
    }
    incr burst
    if {!$on} {
        avr::pin write $yen 0
        set on 1
    }
    if {$pos < $target} {
        avr::pin write $ydir 0
        incr pos
    } else {
        avr::pin write $ydir 1
        incr pos -1
    }
    avr::pin write $ystep 1
    avr::pin write $ystep 0
    set last $now
}

set shown -99999
set sw -1
while {1} {
    poll
    if {$count != $shown} {
        set shown $count
        draw
        at 1
        number $count
        cmd 54
    }
    set s [avr::pin read $xsw]
    if {$s != $sw} {
        set sw $s
        at 3
        if {$s} { sayopen } else { sayclosed }
        cmd 54
    }
}
