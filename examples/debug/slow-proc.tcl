# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A slow proc: the expr of total has no braces, so the interpreter
# substitutes the words first and then parses the expression again at
# each pass of the loop. slow-proc-fixed.tcl has the fix.
# Use: ztcl --time --report slow-proc.tcl
proc total {prices} {
    set sum 0
    foreach p $prices {
        set sum [expr $sum + $p]
    }
    return $sum
}
for {set i 0} {$i < 100000} {incr i} { lappend prices [expr {$i % 7}] }
puts [total $prices]
