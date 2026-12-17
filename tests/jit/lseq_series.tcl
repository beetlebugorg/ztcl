# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: a long series of `lseq`, which ztcl keeps as its
# start, step, and count (#2519). llength, lindex, lrange, and lreverse
# read it in place in a loop; foreach, lsort, and the string form make
# its list once. The .out file comes from tclsh 9.1.
# jit-diff-flags: --tcl 9.1
proc walk {s} {
    set t 0
    for {set i 0} {$i < 200} {incr i} {
        set t [expr {$t + [lindex $s [expr {$i * 7}]] + [llength $s]}]
        set r [lrange $s $i [expr {$i + 1500}]]
        set t [expr {$t + [lindex $r end] + [lindex [lreverse $r] 3]}]
    }
    return $t
}
proc each {s} {
    set t 0
    foreach x $s {set t [expr {$t + $x}]}
    return $t
}
foreach s [list [lseq 5000] [lseq 3 count 4000 by -2] [lseq 0.5 to 900 by 0.25] [lseq 10 9223372036854775000]] {
    puts [walk $s]
    if {[llength $s] < 100000} {
        puts [each $s]
        puts [string length $s]
        puts [lindex [lsort -real -decreasing $s] 0]
    }
}
set big [lseq 0x7fffffffffffffff]
puts [list [llength $big] [lindex $big end] [lindex $big 9223372036854775800]]
