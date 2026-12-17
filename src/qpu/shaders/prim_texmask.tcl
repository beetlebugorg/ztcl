# The texmask primitive: the tex primitive, with the weight also times a
# mask: mul8(mul8(texel alpha, mask), a).
# Uniforms: a sr sg sb sa af x0 y0, the bus address of texel (0, 0), its width,
# height, and bytes of a row, u0 v0 in 16.16, the steps ux uy vx vy (a
# magnitude and a sign each), 1, then the address of the mask, sx, and
# sy.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set a [qpu uniform]
set sr [qpu uniform]
set sg [qpu uniform]
set sb [qpu uniform]
set sa [qpu uniform]
set af [qpu uniform]
set x0 [qpu uniform]
set y0 [qpu uniform]
set t0 [qpu uniform]
set tw [qpu uniform]
set th [qpu uniform]
set ts [qpu uniform]
set u0 [qpu uniform]
set v0 [qpu uniform]
set uxm [qpu uniform]
set uxn [qpu uniform]
set uym [qpu uniform]
set uyn [qpu uniform]
set vxm [qpu uniform]
set vxn [qpu uniform]
set vym [qpu uniform]
set vyn [qpu uniform]
set masked [qpu uniform]
set m0 [qpu uniform]
set sx [qpu uniform]
set sy [qpu uniform]
set dx [expr {[qpu x] - $x0}]
set dy [expr {[qpu y] - $y0}]
set u [expr {($u0 + [step $uxm $uxn $dx] + [step $uym $uyn $dy]) >> 16}]
set v [expr {($v0 + [step $vxm $vxn $dx] + [step $vym $vyn $dy]) >> 16}]
set tu [clampto $u [expr {$tw - 1}]]
set tv [clampto $v [expr {$th - 1}]]
set c [qpu load [expr {$t0 + $tv * $ts + $tu * 4}]]
set m [byteat [expr {$m0 + $dx * $sx + $dy * $sy}]]
set w [mul8 [mul8 [expr {($c >> 24) & 255}] $m] $a]
qpu write [over [qpu tile] [expr {$c & 255}] [expr {($c >> 8) & 255}] [expr {($c >> 16) & 255}] $w $sr $sg $sb $sa $af]
