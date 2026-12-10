# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A small random number generator with a fixed seed, for the tools that
# make test data. It is the xorshift128 generator of Marsaglia on 32-bit
# words, so the same seed gives the same numbers in each Tcl. It is not
# for secrets. Load it with `source`.
#
#   rng::seed N          starts a new sequence
#   rng::next            a number from 0 to 2^32 - 1
#   rng::int LO HI       an integer from LO to HI, both included
#   rng::real            a number from 0 up to 1
#   rng::choice LIST     one element of LIST
#   rng::pick CUM        an index by the cumulative weights CUM (see rng::cum)
#   rng::cum WEIGHTS     the cumulative sums of a list of weights
#   rng::sample LIST N   N elements of LIST, in random order, with no repeats
#   rng::bytes N         N random bytes

namespace eval rng {
    variable x 123456789 y 362436069 z 521288629 w 88675123
}

proc rng::seed {n} {
    variable x
    variable y
    variable z
    variable w
    # The state comes from a hash of the seed, so a small seed is fine.
    set s [expr {($n * 2654435761 + 1) & 0xffffffff}]
    foreach v {x y z w} {
        set s [expr {($s * 1664525 + 1013904223) & 0xffffffff}]
        set $v [expr {$s ^ 0x9e3779b9}]
    }
    for {set i 0} {$i < 16} {incr i} {next}
}

proc rng::next {} {
    variable x
    variable y
    variable z
    variable w
    set t [expr {($x ^ ($x << 11)) & 0xffffffff}]
    set x $y
    set y $z
    set z $w
    set w [expr {($w ^ ($w >> 19)) ^ ($t ^ ($t >> 8))}]
    return $w
}

proc rng::int {lo hi} {
    return [expr {$lo + [next] % ($hi - $lo + 1)}]
}

proc rng::real {} {
    return [expr {[next] / 4294967296.0}]
}

proc rng::choice {list} {
    return [lindex $list [expr {[next] % [llength $list]}]]
}

proc rng::cum {weights} {
    set sum 0.0
    set out {}
    foreach w $weights {
        set sum [expr {$sum + $w}]
        lappend out $sum
    }
    return $out
}

# The index of the first cumulative weight above a random point.
proc rng::pick {cum} {
    set point [expr {[real] * [lindex $cum end]}]
    set lo 0
    set hi [expr {[llength $cum] - 1}]
    while {$lo < $hi} {
        set mid [expr {($lo + $hi) / 2}]
        if {[lindex $cum $mid] > $point} {
            set hi $mid
        } else {
            set lo [expr {$mid + 1}]
        }
    }
    return $lo
}

proc rng::sample {list n} {
    set out {}
    set len [llength $list]
    for {set i 0} {$i < $n} {incr i} {
        set j [expr {$i + [next] % ($len - $i)}]
        set tmp [lindex $list $j]
        lset list $j [lindex $list $i]
        lset list $i $tmp
        lappend out $tmp
    }
    return $out
}

proc rng::bytes {n} {
    # The loop has its own copy of the state, for speed.
    variable x
    variable y
    variable z
    variable w
    set out ""
    set left $n
    while {$left > 0} {
        set chunk [expr {min($left, 4096)}]
        set words {}
        for {set i 0} {$i < ($chunk + 3) / 4} {incr i} {
            set t [expr {($x ^ ($x << 11)) & 0xffffffff}]
            set x $y
            set y $z
            set z $w
            set w [expr {($w ^ ($w >> 19)) ^ ($t ^ ($t >> 8))}]
            lappend words $w
        }
        append out [string range [binary format iu* $words] 0 [expr {$chunk - 1}]]
        incr left -$chunk
    }
    return $out
}
