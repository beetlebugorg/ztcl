# The mask primitive: the color with the weight mul8(mask, a).
# Uniforms: r g b a sr sg sb sa af, the bus address of the texel of (x0, y0),
# sx, sy, x0, y0.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set r [qpu uniform]
set g [qpu uniform]
set b [qpu uniform]
set a [qpu uniform]
set sr [qpu uniform]
set sg [qpu uniform]
set sb [qpu uniform]
set sa [qpu uniform]
set af [qpu uniform]
set m0 [qpu uniform]
set sx [qpu uniform]
set sy [qpu uniform]
set x0 [qpu uniform]
set y0 [qpu uniform]
set m [byteat [expr {$m0 + ([qpu x] - $x0) * $sx + ([qpu y] - $y0) * $sy}]]
qpu write [over [qpu tile] $r $g $b [mul8 $m $a] $sr $sg $sb $sa $af]
