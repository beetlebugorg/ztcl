# The erase primitive ("destination out", the holes of ztk): each of
# the 4 bytes of the pixel times 255 - w, with the weight w = mul8(mask,
# a). A mask with sx 0 and sy 0 is one byte for each pixel.
# Uniforms: a, the bus address of the mask byte of (x0, y0), sx, sy, x0,
# y0.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
set a [qpu uniform]
set m0 [qpu uniform]
set sx [qpu uniform]
set sy [qpu uniform]
set x0 [qpu uniform]
set y0 [qpu uniform]
set at [expr {$m0 + ([qpu x] - $x0) * $sx + ([qpu y] - $y0) * $sy}]
set k [expr {255 - [mul8 [byteat $at] $a]}]
set d [qpu tile]
set c0 [div255 [expr {($d & 255) * $k}]]
set c1 [div255 [expr {(($d >> 8) & 255) * $k}]]
set c2 [div255 [expr {(($d >> 16) & 255) * $k}]]
set c3 [div255 [expr {(($d >> 24) & 255) * $k}]]
qpu write [expr {$c0 | ($c1 << 8) | ($c2 << 16) | ($c3 << 24)}]
