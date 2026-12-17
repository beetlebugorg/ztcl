# The board test of the float math of the QPU (`v3d.blendTest`): the X of
# the pixel is the coverage, its Y the byte of the destination. The blend
# of the CPU raster for one channel, in the same order of operations:
#
#     o = c255 * a + d * (1 - a)
#
# Uniforms: the bus address of 256 floats `a` (one for each coverage),
# the color byte times 255, and the mode of the output: 0 the bits of o,
# 1 round(o), 2 int(o).
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set table [qpu uniform]
set c255 [qpu uniformf]
set mode [qpu uniform]
set a [qpu loadf [expr {$table + [qpu x] * 4}]]
set o [expr {$c255 * $a + [qpu y] * (1.0 - $a)}]
set out [qpu bits $o]
if {$mode == 1} {
    set out [expr {round($o)}]
} elseif {$mode == 2} {
    set out [expr {int($o)}]
}
qpu write $out
