# The bilin primitive: the bilinear sample of an RGBA texture at an affine
# position (the four texels around it, mixed with 8-bit fractions), with
# the weight mul8(sample alpha, a).
# Uniforms: a sr sg sb sa af x0 y0, the bus address of texel (0, 0), its width,
# height, and bytes of a row, u0 v0 in 16.16, the steps ux uy vx vy (a
# magnitude and a sign each), then edge: 0 for a texture with a border
# texel (the start of a read stops 2 texels before the end), 1 with none.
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
set edge [qpu uniform]
set dx [expr {[qpu x] - $x0}]
set dy [expr {[qpu y] - $y0}]
set u [expr {$u0 + [step $uxm $uxn $dx] + [step $uym $uyn $dy]}]
set v [expr {$v0 + [step $vxm $vxn $dx] + [step $vym $vyn $dy]}]
set lx [expr {max($tw - 2 + $edge, 0)}]
set ly [expr {max($th - 2 + $edge, 0)}]
set cu [expr {min(max($u, 0), $lx << 16)}]
set cv [expr {min(max($v, 0), $ly << 16)}]
set x0t [expr {$cu >> 16}]
set y0t [expr {$cv >> 16}]
set fx [expr {($cu >> 8) & 255}]
set fy [expr {($cv >> 8) & 255}]
set x1t [expr {min($x0t + 1, $tw - 1)}]
set y1t [expr {min($y0t + 1, $th - 1)}]
set c00 [qpu load [expr {$t0 + $y0t * $ts + $x0t * 4}]]
set c10 [qpu load [expr {$t0 + $y0t * $ts + $x1t * 4}]]
set c01 [qpu load [expr {$t0 + $y1t * $ts + $x0t * 4}]]
set c11 [qpu load [expr {$t0 + $y1t * $ts + $x1t * 4}]]
set ox [expr {256 - $fx}]
set oy [expr {256 - $fy}]
set r [lerp4 $c00 $c10 $c01 $c11 0 $fx $ox $fy $oy]
set g [lerp4 $c00 $c10 $c01 $c11 8 $fx $ox $fy $oy]
set b [lerp4 $c00 $c10 $c01 $c11 16 $fx $ox $fy $oy]
set ta [lerp4 $c00 $c10 $c01 $c11 24 $fx $ox $fy $oy]
qpu write [over [qpu tile] $r $g $b [mul8 $ta $a] $sr $sg $sb $sa $af]
