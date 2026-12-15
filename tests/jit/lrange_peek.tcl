# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: `lrange $v first last` in a proc, with a list that
# the cell owns. The result stays the same after writes in place to the
# list: lappend, lset, and lreplace. Also end-based and empty ranges, a
# long range, a text that is not a list, a bad index, a trace on the
# variable, and a new lrange command (#2487).
proc stack {n} {
    set s {}
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        lappend s $i
        lassign [lrange $s end-1 end] a b
        set top [lrange $s end-1 end]
        lappend s x
        lset s end y
        set s [lreplace $s end end]
        lappend out $a/$b/$top
    }
    return [list $out $s]
}
puts [stack 6]
proc long {} {
    set l {}
    for {set i 0} {$i < 300} {incr i} { lappend l $i }
    set k 10
    set mid [lrange $l $k end-$k]
    lset l 20 changed
    lappend l more
    return [list [llength $mid] [lindex $mid 10] [lindex $l 20] [lrange $mid end-2 end]]
}
puts [long]
proc edges {} {
    set l {a b c d}
    set j 2
    list [lrange $l 2 1] [lrange $l -5 0] [lrange $l end end+3] [lrange $l 1+1 end-0] \
        [lrange $l $j [expr {$j + 1}]] [lrange "x  y {z w}" 1 end]
}
puts [edges]
proc bad {l i} {
    lrange $l $i end
}
foreach {l i} [list {a b c} foo {a b c} end-x {a {b} c} 1.5 "a \{b" 0] {
    puts [list [catch {bad $l $i} m] $m]
    puts $::errorInfo
}
proc traced {} {
    set l {p q r}
    trace add variable l read {apply {args { lappend ::seen read }}}
    set r [lrange $l 0 1]
    lappend l s
    list $r $l
}
set seen {}
puts [list [traced] $seen]
proc after_rename {} {
    set l {1 2 3}
    lrange $l 0 1
}
puts [after_rename]
rename lrange real_lrange
proc lrange {args} { return "mine:[join $args ,]" }
puts [after_rename]
rename lrange {}
rename real_lrange lrange
puts [after_rename]
