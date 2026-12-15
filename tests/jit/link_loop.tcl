# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: tier 2 keeps a slot that links to a plain cell
# (`upvar`, `global`, `variable`) in a register. Two slots that reach one
# cell, a link that a call in the loop points at another cell, and an
# unset of the target through a call each give the result of the
# interpreter.
proc bump {name n} {
    upvar 1 $name c
    for {set i 0} {$i < $n} {incr i} { incr c $i }
}
proc sumUp {n} {
    set total 7
    bump total $n
    return $total
}
puts [sumUp 3000]
set g 0
proc globalLoop {n} {
    global g
    for {set i 0} {$i < $n} {incr i} { set g [expr {$g + 2 * $i}] }
    return $g
}
puts [globalLoop 3000]
puts $g
namespace eval ns { variable v 1.5 }
proc nsLoop {n} {
    variable ::ns::v
    for {set i 0} {$i < $n} {incr i} { set v [expr {$v * 1.0001}] }
    return [format %.6f $v]
}
puts [nsLoop 3000]
# Two slots of one cell: a write of one is a read of the other.
proc alias {n} {
    set x 0
    upvar 0 x y
    for {set i 0} {$i < $n} {incr i} {
        incr x
        set y [expr {$y + 10}]
    }
    return [list $x $y]
}
puts [alias 3000]
# Two links to one cell.
proc twoLinks {a b n} {
    upvar 1 $a p $b q
    for {set i 0} {$i < $n} {incr i} {
        incr p
        incr q 2
    }
    return [list $p $q]
}
proc callTwo {n} {
    set u 0
    set w 0
    set r [twoLinks u w $n]
    lappend r [twoLinks u u $n]
    lappend r $u $w
    return $r
}
puts [callTwo 3000]
# A call in the loop points the link at another cell.
proc relink {which} {
    uplevel 1 [list upvar 0 $which cur]
}
proc relinkLoop {n} {
    set a 0
    set b 100
    upvar 0 a cur
    for {set i 0} {$i < $n} {incr i} {
        incr cur
        if {$i == $n / 2} { relink b }
    }
    return [list $a $b $cur]
}
puts [relinkLoop 3000]
# A call in the loop points the link at the cell of another slot of the
# loop.
proc relinkSame {n} {
    set a 0
    set b 0
    upvar 0 a cur
    for {set i 0} {$i < $n} {incr i} {
        incr cur
        incr b 3
        if {$i == $n / 2} { relink b }
    }
    return [list $a $b $cur]
}
puts [relinkSame 3000]
# A call in the loop unsets the target, then sets it to a string.
proc drop {name} { uplevel #0 [list unset $name] }
set h 0
proc unsetLoop {n} {
    global h
    set r {}
    for {set i 0} {$i < $n} {incr i} {
        incr h
        if {$i == $n / 2} {
            drop h
            set h abc
            set r [string length $h]
            set h 0
        }
    }
    return [list $r $h]
}
puts [unsetLoop 3000]
# A link to an element is no plain cell.
proc elemLoop {n} {
    set arr(k) 0
    upvar 0 arr(k) e
    for {set i 0} {$i < $n} {incr i} { incr e }
    return $arr(k)
}
puts [elemLoop 3000]
# An overflow and an error in the loop write the register to the target.
proc over {name} {
    upvar 1 $name c
    for {set i 0} {$i < 5000} {incr i} {
        incr c 4000000000000000000
    }
    return $c
}
proc callOver {} {
    set z 0
    set r [over z]
    return [list $r $z]
}
puts [callOver]
proc fail {name} {
    upvar 1 $name c
    for {set i 0} {$i < 5000} {incr i} {
        incr c
        if {$i == 4000} { error "stop at $c" }
    }
}
proc callFail {} {
    set z 1
    catch {fail z} m
    return [list $m $z]
}
puts [callFail]
