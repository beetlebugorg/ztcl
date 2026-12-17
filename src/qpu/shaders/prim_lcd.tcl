# The lcd primitive: each channel with the weight mul8(its coverage, a).
# Uniforms: as the mask primitive; a pixel has 3 bytes of coverage.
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
set m0 [qpu uniform]
set sx [qpu uniform]
set sy [qpu uniform]
set x0 [qpu uniform]
set y0 [qpu uniform]
set at [expr {$m0 + ([qpu x] - $x0) * $sx + ([qpu y] - $y0) * $sy}]
set dst [qpu tile]
set keep [expr {~((255 << $sr) | (255 << $sg) | (255 << $sb))}]
set nr [mix $r [chan $dst $sr] [mul8 [byteat $at] $a]]
set ng [mix $g [chan $dst $sg] [mul8 [byteat [expr {$at + 1}]] $a]]
set nb [mix $b [chan $dst $sb] [mul8 [byteat [expr {$at + 2}]] $a]]
qpu write [expr {($dst & $keep) | ($nr << $sr) | ($ng << $sg) | ($nb << $sb)}]
