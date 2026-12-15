# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The 32-bit fast path of `/` and `%` (tools/jit/rules/x64.rules): both
# operands in [0, 2^32) take `div`, each other pair takes `idiv` with the
# floor of Tcl. The values cross the bounds 2^31 and 2^32 and the signs.
proc dm {} {
    set out {}
    foreach a {0 1 7 100 2147483647 2147483648 4294967295 4294967296 9223372036854775807 -1 -7 -4294967296 -9223372036854775807} {
        foreach b {1 2 3 7 2147483648 4294967295 4294967296 -1 -3 -4294967295} {
            lappend out [expr {$a / $b}] [expr {$a % $b}]
        }
    }
    return [llength $out]:[join $out ,]
}
proc hash {n} { set h 0; for {set i 0} {$i < $n} {incr i} { set h [expr {($h * 31 + $i) % 1000003}]; set q [expr {$h / 7}] }; list $h $q }
proc hashneg {n} { set h 0; for {set i 0} {$i < $n} {incr i} { set h [expr {($h * 31 - $i) % 1000003}]; set q [expr {$h / -7}] }; list $h $q }
puts [dm]
puts [list [hash 5000] [hashneg 5000]]
