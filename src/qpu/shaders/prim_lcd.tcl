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
set sa [qpu uniform]
set af [qpu uniform]
set m0 [qpu uniform]
set sx [qpu uniform]
set sy [qpu uniform]
set x0 [qpu uniform]
set y0 [qpu uniform]
set at [expr {$m0 + ([qpu x] - $x0) * $sx + ([qpu y] - $y0) * $sy}]
set m0b [byteat $at]
set m1b [byteat [expr {$at + 1}]]
set m2b [byteat [expr {$at + 2}]]
# A target with alpha has no order of subpixels: the mean of the three.
set wm [mul8 [div255 [expr {($m0b + $m1b + $m2b) * 85}]] $a]
set wr [expr {$af * $wm + (1 - $af) * [mul8 $m0b $a]}]
set wg [expr {$af * $wm + (1 - $af) * [mul8 $m1b $a]}]
set wb [expr {$af * $wm + (1 - $af) * [mul8 $m2b $a]}]
set dst [qpu tile]
set nr [mix $r [chan $dst $sr] $wr]
set ng [mix $g [chan $dst $sg] $wg]
set nb [mix $b [chan $dst $sb] $wb]
set na [mix 255 [chan $dst $sa] [expr {$wm * $af + 255 * (1 - $af)}]]
qpu write [expr {($nr << $sr) | ($ng << $sg) | ($nb << $sb) | ($na << $sa)}]
