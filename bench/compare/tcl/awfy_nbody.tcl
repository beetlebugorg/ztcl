# Are We Fast Yet: NBody. Moves the sun and the four outer planets for N
# steps of 0.01 days and prints the energy of the system. A field of
# the bodies is an array indexed by the number of the body. The energy
# is -0.1690859889909308 after 250000 steps and -0.16907495402506745
# after 1 step.
# A port of NBody of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: Revised BSD, see licenses/awfy-benchmarks-game-BSD.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set steps [expr {$argc > 0 ? [lindex $argv 0] : 250000}]

set PI 3.141592653589793
set SOLAR_MASS [expr {4 * $PI * $PI}]
set DAYS_PER_YEAR 365.24

proc body {i x y z vx vy vz mass} {
    global X Y Z VX VY VZ M SOLAR_MASS DAYS_PER_YEAR
    set X($i) $x
    set Y($i) $y
    set Z($i) $z
    set VX($i) [expr {$vx * $DAYS_PER_YEAR}]
    set VY($i) [expr {$vy * $DAYS_PER_YEAR}]
    set VZ($i) [expr {$vz * $DAYS_PER_YEAR}]
    set M($i) [expr {$mass * $SOLAR_MASS}]
}

proc createSystem {} {
    global VX VY VZ M SOLAR_MASS
    body 0 0.0 0.0 0.0 0.0 0.0 0.0 1.0
    body 1 4.84143144246472090e+00 -1.16032004402742839e+00 \
        -1.03622044471123109e-01 1.66007664274403694e-03 \
        7.69901118419740425e-03 -6.90460016972063023e-05 \
        9.54791938424326609e-04
    body 2 8.34336671824457987e+00 4.12479856412430479e+00 \
        -4.03523417114321381e-01 -2.76742510726862411e-03 \
        4.99852801234917238e-03 2.30417297573763929e-05 \
        2.85885980666130812e-04
    body 3 1.28943695621391310e+01 -1.51111514016986312e+01 \
        -2.23307578892655734e-01 2.96460137564761618e-03 \
        2.37847173959480950e-03 -2.96589568540237556e-05 \
        4.36624404335156298e-05
    body 4 1.53796971148509165e+01 -2.59193146099879641e+01 \
        1.79258772950371181e-01 2.68067772490389322e-03 \
        1.62824170038242295e-03 -9.51592254519715870e-05 \
        5.15138902046611451e-05
    set px 0.0
    set py 0.0
    set pz 0.0
    for {set i 0} {$i < 5} {incr i} {
        set px [expr {$px + $VX($i) * $M($i)}]
        set py [expr {$py + $VY($i) * $M($i)}]
        set pz [expr {$pz + $VZ($i) * $M($i)}]
    }
    set VX(0) [expr {0.0 - ($px / $SOLAR_MASS)}]
    set VY(0) [expr {0.0 - ($py / $SOLAR_MASS)}]
    set VZ(0) [expr {0.0 - ($pz / $SOLAR_MASS)}]
}

proc advance {dt} {
    global X Y Z VX VY VZ M
    for {set i 0} {$i < 5} {incr i} {
        for {set j [expr {$i + 1}]} {$j < 5} {incr j} {
            set dx [expr {$X($i) - $X($j)}]
            set dy [expr {$Y($i) - $Y($j)}]
            set dz [expr {$Z($i) - $Z($j)}]
            set dSquared [expr {$dx * $dx + $dy * $dy + $dz * $dz}]
            set distance [expr {sqrt($dSquared)}]
            set mag [expr {$dt / ($dSquared * $distance)}]
            set VX($i) [expr {$VX($i) - ($dx * $M($j) * $mag)}]
            set VY($i) [expr {$VY($i) - ($dy * $M($j) * $mag)}]
            set VZ($i) [expr {$VZ($i) - ($dz * $M($j) * $mag)}]
            set VX($j) [expr {$VX($j) + ($dx * $M($i) * $mag)}]
            set VY($j) [expr {$VY($j) + ($dy * $M($i) * $mag)}]
            set VZ($j) [expr {$VZ($j) + ($dz * $M($i) * $mag)}]
        }
    }
    for {set i 0} {$i < 5} {incr i} {
        set X($i) [expr {$X($i) + $dt * $VX($i)}]
        set Y($i) [expr {$Y($i) + $dt * $VY($i)}]
        set Z($i) [expr {$Z($i) + $dt * $VZ($i)}]
    }
}

proc energy {} {
    global X Y Z VX VY VZ M
    set e 0.0
    for {set i 0} {$i < 5} {incr i} {
        set e [expr {$e + 0.5 * $M($i) * ($VX($i) * $VX($i) \
            + $VY($i) * $VY($i) + $VZ($i) * $VZ($i))}]
        for {set j [expr {$i + 1}]} {$j < 5} {incr j} {
            set dx [expr {$X($i) - $X($j)}]
            set dy [expr {$Y($i) - $Y($j)}]
            set dz [expr {$Z($i) - $Z($j)}]
            set distance [expr {sqrt($dx * $dx + $dy * $dy + $dz * $dz)}]
            set e [expr {$e - ($M($i) * $M($j)) / $distance}]
        }
    }
    return $e
}

createSystem
for {set i 0} {$i < $steps} {incr i} {
    advance 0.01
}
set result [energy]
set expected [dict create 250000 -0.1690859889909308 1 -0.16907495402506745]
if {[dict exists $expected $steps] && $result != [dict get $expected $steps]} {
    error "NBody: wrong result $result"
}
puts "NBody $result ok"
