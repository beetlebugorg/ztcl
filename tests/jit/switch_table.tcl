# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# switch -- with 4 or more exact arms: the interpreter jumps to the one
# test that can match from a table of hashes (#2487).
proc sw {x} {
    switch -- $x {
        a { return A } bb { return B } ccc - dd { return CD } e { return E }
        "" { return EMPTY } 12 { return TWELVE } default { return D:$x }
    }
}
proc nodef {x} { set r -; switch -- $x { p { set r P } q { set r Q } r { set r R } s { set r S } }; return $r }
proc dup {x} { switch -- $x { a { return 1 } b { return 2 } a { return 3 } c { return 4 } d { return 5 } } }
set out {}
foreach v {a bb ccc dd e "" 12 x ab cc A} { lappend out [sw $v] }
lappend out [sw 12] [sw [expr {6*2}]] [sw 0x0c]
foreach v {p q r s t} { lappend out [nodef $v] }
lappend out [dup a] [dup d] [dup z]
# Many arms in a loop, the subject from a list.
proc many {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        switch -- [lindex {k0 k1 k2 k3 k4 k5 k6 k7 zz} [expr {$i % 9}]] {
            k0 { incr s 1 } k1 { incr s 2 } k2 { incr s 3 } k3 { incr s 4 } k4 { incr s 5 }
            k5 { incr s 6 } k6 { incr s 7 } k7 { incr s 8 }
        }
    }
    return $s
}
lappend out [many 1000]
puts $out
