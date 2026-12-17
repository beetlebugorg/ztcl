# The procs of the integer raster spec of ztk (docs/dev/raster-spec.md
# of ztk), for the shaders of its primitives. Each shader of a primitive
# is this text, then its own. On a target with alpha (the flag AF is 1)
# the alpha byte blends as a color of 255; on an opaque target (AF 0) it
# is 255, as mix(255, d, 255) is 255.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

# x / 255, rounded to the nearest, for 0 <= x <= 255 * 255.
proc div255 {x} {
    set t [expr {$x + 128}]
    return [expr {($t + ($t >> 8)) >> 8}]
}

proc mul8 {a b} {
    return [div255 [expr {$a * $b}]]
}

# The blend of the color byte c with the weight w over the byte d.
proc mix {c d w} {
    return [div255 [expr {$c * $w + $d * (255 - $w)}]]
}

# The byte of the tile word DST at the bit S.
proc chan {dst s} {
    return [expr {($dst >> $s) & 255}]
}

# The tile word DST with the color R G B blended with the weight W. SR SG
# SB SA are the bits of the channels in the word, and AF the flag of a
# target with alpha.
proc over {dst r g b w sr sg sb sa af} {
    set nr [mix $r [chan $dst $sr] $w]
    set ng [mix $g [chan $dst $sg] $w]
    set nb [mix $b [chan $dst $sb] $w]
    set na [mix 255 [chan $dst $sa] [expr {$w * $af + 255 * (1 - $af)}]]
    return [expr {($nr << $sr) | ($ng << $sg) | ($nb << $sb) | ($na << $sa)}]
}

# The byte of memory at the bus address ADDR.
proc byteat {addr} {
    return [expr {([qpu load $addr] >> (($addr & 3) * 8)) & 255}]
}

# The step MAG (with NEG 1 for a step down) times N.
proc step {mag neg n} {
    set p [expr {$mag * $n}]
    return [expr {$neg != 0 ? -$p : $p}]
}

# min(max(v, 0), hi)
proc clampto {v hi} {
    return [expr {min(max($v, 0), $hi)}]
}

# The bilinear mix of the byte at bit S of four texel words, with the
# 8-bit fractions FX FY and their rests OX = 256 - FX, OY = 256 - FY.
proc lerp4 {c00 c10 c01 c11 s fx ox fy oy} {
    set top [expr {(($c00 >> $s) & 255) * $ox + (($c10 >> $s) & 255) * $fx}]
    set bot [expr {(($c01 >> $s) & 255) * $ox + (($c11 >> $s) & 255) * $fx}]
    return [expr {($top * $oy + $bot * $fy + 32768) >> 16}]
}
