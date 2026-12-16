# Are We Fast Yet: Mandelbrot. Computes a size x size bitmap of the
# Mandelbrot set with 50 iterations at most for each point, and folds
# the bytes of the bitmap into one number with xor. The result is 191
# for size 500, 50 for size 750, and 128 for size 1.
# A port of Mandelbrot of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: Revised BSD, see licenses/awfy-benchmarks-game-BSD.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set size [expr {$argc > 0 ? [lindex $argv 0] : 500}]

proc mandelbrot {size} {
    set sum 0
    set byteAcc 0
    set bitNum 0
    set y 0
    while {$y < $size} {
        set ci [expr {(2.0 * $y / $size) - 1.0}]
        set x 0
        while {$x < $size} {
            set zrzr 0.0
            set zi 0.0
            set zizi 0.0
            set cr [expr {(2.0 * $x / $size) - 1.5}]
            set z 0
            set notDone 1
            set escape 0
            while {$notDone && $z < 50} {
                set zr [expr {$zrzr - $zizi + $cr}]
                set zi [expr {2.0 * $zr * $zi + $ci}]
                set zrzr [expr {$zr * $zr}]
                set zizi [expr {$zi * $zi}]
                if {$zrzr + $zizi > 4.0} {
                    set notDone 0
                    set escape 1
                }
                incr z
            }
            set byteAcc [expr {($byteAcc << 1) + $escape}]
            incr bitNum
            if {$bitNum == 8} {
                set sum [expr {$sum ^ $byteAcc}]
                set byteAcc 0
                set bitNum 0
            } elseif {$x == $size - 1} {
                set byteAcc [expr {$byteAcc << (8 - $bitNum)}]
                set sum [expr {$sum ^ $byteAcc}]
                set byteAcc 0
                set bitNum 0
            }
            incr x
        }
        incr y
    }
    return $sum
}

set expected [dict create 500 191 750 50 1 128]
set result [mandelbrot $size]
if {[dict exists $expected $size] && $result != [dict get $expected $size]} {
    error "Mandelbrot: wrong result $result"
}
puts "Mandelbrot $result ok"
