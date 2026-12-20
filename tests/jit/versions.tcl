# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The versions of tier 1 (src/jit/ctx.zig): a fact of a version must
# stop holding when a link, an alias, a trace, or a shimmer changes a
# cell. Each proc runs its loop many times, so the version code runs.

# Two names of one cell: a store of a string through one name ends the
# integer fact of the other.
proc alias {n} {
    set a 1
    upvar 0 a b
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        set a [expr {$a + 1}]
        if {$i == 7} {set b x$i}
        if {[catch {set c [expr {$a + 1}]} e]} {lappend out $i; set a 1}
    }
    return [list $a $out]
}
puts [alias 20]

# A link to a global variable: the generic code follows the link, and a
# version leaves for it.
set g 5
proc glob {n} {
    global g
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        set s [expr {$s + $g}]
        set g [expr {$g + 1}]
        if {$i == 10} {set g 2.5}
    }
    return [list $s $g]
}
puts [glob 30]

# A trace added in the middle of a loop runs at each write after it.
proc traced {n} {
    set x 0
    set hits 0
    for {set i 0} {$i < $n} {incr i} {
        set x [expr {$x + $i}]
        if {$i == 50} {trace add variable x write {apply {{args} {upvar 1 hits h; incr h}}}}
    }
    return [list $x $hits]
}
puts [traced 100]

# An integer that grows past 64 bits, and a value that is a string
# with the text of an integer.
proc grow {n} {
    set x 1
    set y "7"
    for {set i 0} {$i < $n} {incr i} {
        set x [expr {$x * 3}]
        set y [expr {$y + $i}]
        if {$i == 20} {set y " 12 "}
    }
    return [list $x $y]
}
puts [grow 60]

# lindex with an index from a fast path, and an index that is a string.
proc pick {n} {
    set l {a b c d e f g}
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        set k [expr {$i % 7}]
        lappend out [lindex $l $k]
        set j [expr {$i % 3}]
        if {$i == 5} {set j end}
        lappend out [lindex $l $j]
    }
    return [join $out ""]
}
puts [pick 20]

# The loop variable becomes a double, then a string, in the loop.
proc kinds {n} {
    set s 0
    for {set i 0} {$i < $n} {set i [expr {$i + 1}]} {
        if {$i == 30} {set i 30.0}
        if {$i == 41.0} {set i 42}
        set s [expr {$s + $i}]
        if {$s > 100000} break
    }
    return [list $s $i]
}
puts [kinds 60]

# An unset of the variable in the loop, then a new value.
proc gone {n} {
    set x 0
    set out 0
    for {set i 0} {$i < $n} {incr i} {
        set x [expr {$x + 2}]
        if {$i % 9 == 4} {unset x; set x $i}
        incr out [expr {$x > 10}]
    }
    return [list $x $out]
}
puts [gone 40]

# A rename of a core command in the loop ends the inline forms.
proc renamed {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        incr s $i
        if {$i == 15} {rename ::set ::_set; proc ::set {args} {uplevel 1 [list ::_set {*}$args]}}
        set s [expr {$s + 1}]
    }
    rename ::set {}
    rename ::_set ::set
    return $s
}
puts [renamed 30]
