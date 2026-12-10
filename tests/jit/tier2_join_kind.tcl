# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: a math function of tier 2 that ends a branch of
# `?:`. At the join, the kind of its result merges with the kind of the
# other branch, so the code of the function must use the kind that it
# makes, not the kind at the join. proc-fuzz found it with the seed
# 20261208.
proc f {} {
    set s 0.0
    for {set i 0} {$i < 20} {incr i} {
        set s [expr {$s + ($i > 9 ? 1 : sqrt($i))}]
    }
    return $s
}
proc g {} {
    set s 0
    for {set i 0} {$i < 20} {incr i} {
        set s [expr {$s + ($i > 9 ? 1.5 : abs($i - 5))}]
    }
    return $s
}
proc h {} {
    set s 0
    for {set i 0} {$i < 20} {incr i} {
        set s [expr {$s + ($i > 9 ? 2 : double($i))}]
    }
    return $s
}
puts [f]
puts [g]
puts [h]
