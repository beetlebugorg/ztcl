# The box primitive: a box with round corners and a border, with the
# coverage of each pixel from its shape (proc cover). The fill takes the
# inner box, and the border the rest of the outer box.
# Uniforms: the fill fr fg fb fa, the border br bg bb ba, sr sg sb sa af,
# the outer box x0 y0 x1 y1 and its radius ro, the border width bw and the
# inner radius ri, in 256ths of a pixel.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set fr [qpu uniform]
set fg [qpu uniform]
set fb [qpu uniform]
set fa [qpu uniform]
set br [qpu uniform]
set bg [qpu uniform]
set bb [qpu uniform]
set ba [qpu uniform]
set sr [qpu uniform]
set sg [qpu uniform]
set sb [qpu uniform]
set sa [qpu uniform]
set af [qpu uniform]
set x0 [qpu uniform]
set y0 [qpu uniform]
set x1 [qpu uniform]
set y1 [qpu uniform]
set ro [qpu uniform]
set bw [qpu uniform]
set ri [qpu uniform]
set px [expr {([qpu x] << 8) + 128}]
set py [expr {([qpu y] << 8) + 128}]
set co [cover $px $py $x0 $y0 $x1 $y1 $ro]
set ci [cover $px $py [expr {$x0 + $bw}] [expr {$y0 + $bw}] [expr {$x1 - $bw}] [expr {$y1 - $bw}] $ri]
set d [over [qpu tile] $fr $fg $fb [mul8 $ci $fa] $sr $sg $sb $sa $af]
qpu write [over $d $br $bg $bb [mul8 [expr {max($co - $ci, 0)}] $ba] $sr $sg $sb $sa $af]
