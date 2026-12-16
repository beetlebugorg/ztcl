# Are We Fast Yet: Bounce. 100 balls move in a box for 50 steps and
# bounce off the walls. A ball is a list {x y xVel yVel}. The result is
# the count of bounces, 1331 for each run.
# A port of Bounce of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1500}]

set seed 74755
proc nextRandom {} {
    global seed
    set seed [expr {(($seed * 1309) + 13849) & 65535}]
}

proc newBall {} {
    set x [expr {[nextRandom] % 500}]
    set y [expr {[nextRandom] % 500}]
    set xVel [expr {([nextRandom] % 300) - 150}]
    set yVel [expr {([nextRandom] % 300) - 150}]
    list $x $y $xVel $yVel
}

# Moves the ball in the variable ballVar. Returns 1 if it bounced.
proc bounce {ballVar} {
    upvar 1 $ballVar ball
    lassign $ball x y xVel yVel
    set xLimit 500
    set yLimit 500
    set bounced 0
    incr x $xVel
    incr y $yVel
    if {$x > $xLimit} { set x $xLimit; set xVel [expr {0 - abs($xVel)}]; set bounced 1 }
    if {$x < 0} { set x 0; set xVel [expr {abs($xVel)}]; set bounced 1 }
    if {$y > $yLimit} { set y $yLimit; set yVel [expr {0 - abs($yVel)}]; set bounced 1 }
    if {$y < 0} { set y 0; set yVel [expr {abs($yVel)}]; set bounced 1 }
    set ball [list $x $y $xVel $yVel]
    return $bounced
}

proc benchmark {} {
    global seed
    set seed 74755
    set ballCount 100
    set bounces 0
    set balls {}
    for {set i 0} {$i < $ballCount} {incr i} {
        lappend balls [newBall]
    }
    for {set i 0} {$i < 50} {incr i} {
        for {set b 0} {$b < $ballCount} {incr b} {
            set ball [lindex $balls $b]
            if {[bounce ball]} { incr bounces }
            lset balls $b $ball
        }
    }
    return $bounces
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 1331} { error "Bounce: wrong result $result" }
}
puts "Bounce $result ok"
