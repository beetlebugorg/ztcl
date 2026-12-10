# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A good plugin: it counts the words and gives the five most frequent.
proc run {text} {
    set n 0
    foreach w [regexp -all -inline {[A-Za-z']+} [string tolower $text]] {
        dict incr count $w
        incr n
    }
    set top [lrange [lsort -stride 2 -index 1 -integer -decreasing $count] 0 9]
    set lines [list "$n words, [dict size $count] different"]
    foreach {w c} $top { lappend lines [format "%-12s %d" $w $c] }
    return [join $lines \n]
}
