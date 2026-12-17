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

# The floor of the square root of N, for 0 <= N < 2**31: each step keeps
# one bit of the root when its square stays at most N. A step stops at
# 46340, whose square is the last below 2**31. Integer math only, so the
# QPU and the CPU give the same root.
proc isqrt {n} {
    set r 0
    set t [expr {min($r + 32768, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 16384, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 8192, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 4096, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 2048, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 1024, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 512, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 256, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 128, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 64, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 32, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 16, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 8, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 4, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 2, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    set t [expr {min($r + 1, 46340)}]
    set r [expr {$t * $t <= $n ? $t : $r}]
    return $r
}

# The coverage (0 to 255) of the pixel center PX PY by the box X0 Y0 X1
# Y1 with corners of radius R, all in 256ths of a pixel: one half less
# the signed distance to the edge, over one pixel, as a byte. In a
# corner the distance is the root of the sum of the squares, with each
# side cut at R + 256, which keeps the sum under 2**31 for R up to
# 30720 (120 pixels).
proc cover {px py x0 y0 x1 y1 r} {
    set dx [expr {max($x0 + $r - $px, $px - $x1 + $r)}]
    set dy [expr {max($y0 + $r - $py, $py - $y1 + $r)}]
    set ox [expr {min(max($dx, 0), $r + 256)}]
    set oy [expr {min(max($dy, 0), $r + 256)}]
    set corner [expr {[isqrt [expr {$ox * $ox + $oy * $oy}]] - $r}]
    set sd [expr {min($dx, $dy) > 0 ? $corner : max($dx, $dy) - $r}]
    set c [expr {min(max(128 - $sd, 0), 256)}]
    return [expr {($c * 255 + 128) >> 8}]
}
