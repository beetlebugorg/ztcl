# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The fix of slow-proc.tcl: the expr of total has braces, so the
# expression compiles one time to bytecode with the proc.
# Use: ztcl --time --report slow-proc-fixed.tcl
proc total {prices} {
    set sum 0
    foreach p $prices {
        set sum [expr {$sum + $p}]
    }
    return $sum
}
for {set i 0} {$i < 100000} {incr i} { lappend prices [expr {$i % 7}] }
puts [total $prices]
