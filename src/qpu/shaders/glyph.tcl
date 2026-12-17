# A glyph of the atlas over the tile: the same bytes as `drawGlyph` and
# `blend` of the CPU raster of ztk for a target with no alpha, in the same
# order of the float operations.
#
# Uniforms, in order:
#   page    the bus address of the glyph page (one byte of coverage for
#           each texel)
#   stride  the bytes of a row of the page
#   dx dy   the position on the page minus the position on the screen
#   table   the bus address of 256 floats: the alpha of each coverage,
#           fill alpha * (coverage / 255) * opacity, from the CPU
#   r255 g255 b255  each channel of the color times 255
#   sr sg sb        the bit of each channel in the word of the tile
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set page [qpu uniform]
set stride [qpu uniform]
set dx [qpu uniform]
set dy [qpu uniform]
set table [qpu uniform]
set r255 [qpu uniformf]
set g255 [qpu uniformf]
set b255 [qpu uniformf]
set sr [qpu uniform]
set sg [qpu uniform]
set sb [qpu uniform]

set addr [expr {$page + ([qpu y] + $dy) * $stride + [qpu x] + $dx}]
set cov [expr {([qpu load $addr] >> (($addr & 3) * 8)) & 255}]
set a [qpu loadf [expr {$table + $cov * 4}]]
set dst [qpu tile]
set out $dst
if {$cov != 0 && $a > 0.0} {
    set ia [expr {1.0 - $a}]
    set r [expr {min(max(round($r255 * $a + (($dst >> $sr) & 255) * $ia), 0), 255)}]
    set g [expr {min(max(round($g255 * $a + (($dst >> $sg) & 255) * $ia), 0), 255)}]
    set b [expr {min(max(round($b255 * $a + (($dst >> $sb) & 255) * $ia), 0), 255)}]
    set keep [expr {~((255 << $sr) | (255 << $sg) | (255 << $sb))}]
    set out [expr {($dst & $keep) | ($r << $sr) | ($g << $sg) | ($b << $sb)}]
}
qpu write $out
