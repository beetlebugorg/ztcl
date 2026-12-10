# Graph search: Dijkstra's shortest paths with a binary heap, on a grid
# graph of 200 x 200 nodes whose edge weights come from a fixed linear
# congruential generator, then a breadth-first search for the hop counts.
# Prints the distance to a few nodes and a checksum.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set seed 12345
proc next {} {
    global seed
    set seed [expr {($seed * 1103515245 + 12345) % 2147483648}]
    return [expr {$seed % 100 + 1}]
}

set w 200
set n [expr {$w * $w}]
# adj: for each node, a flat list of neighbor weight pairs.
set adj [lrepeat $n {}]
for {set y 0} {$y < $w} {incr y} {
    for {set x 0} {$x < $w} {incr x} {
        set v [expr {$y * $w + $x}]
        if {$x + 1 < $w} {
            set c [next]
            lset adj $v [concat [lindex $adj $v] [list [expr {$v + 1}] $c]]
            lset adj [expr {$v + 1}] [concat [lindex $adj [expr {$v + 1}]] [list $v $c]]
        }
        if {$y + 1 < $w} {
            set c [next]
            lset adj $v [concat [lindex $adj $v] [list [expr {$v + $w}] $c]]
            lset adj [expr {$v + $w}] [concat [lindex $adj [expr {$v + $w}]] [list $v $c]]
        }
    }
}

# A binary min-heap of {dist node} pairs in a list.
proc push {hv d v} {
    upvar 1 $hv h
    lappend h [list $d $v]
    set i [expr {[llength $h] - 1}]
    while {$i > 0} {
        set p [expr {($i - 1) / 2}]
        if {[lindex $h $p 0] <= $d} break
        lset h $i [lindex $h $p]
        set i $p
    }
    lset h $i [list $d $v]
}
proc pop {hv} {
    upvar 1 $hv h
    set top [lindex $h 0]
    set last [lindex $h end]
    set h [lreplace $h end end]
    set n [llength $h]
    if {$n == 0} { return $top }
    set i 0
    set d [lindex $last 0]
    while 1 {
        set l [expr {2 * $i + 1}]
        if {$l >= $n} break
        set r [expr {$l + 1}]
        set c $l
        if {$r < $n && [lindex $h $r 0] < [lindex $h $l 0]} { set c $r }
        if {[lindex $h $c 0] >= $d} break
        lset h $i [lindex $h $c]
        set i $c
    }
    lset h $i $last
    return $top
}

proc dijkstra {adj n src} {
    set dist [lrepeat $n -1]
    set heap {}
    push heap 0 $src
    while {[llength $heap]} {
        lassign [pop heap] d v
        if {[lindex $dist $v] >= 0} continue
        lset dist $v $d
        foreach {u c} [lindex $adj $v] {
            if {[lindex $dist $u] < 0} { push heap [expr {$d + $c}] $u }
        }
    }
    return $dist
}

proc bfs {adj n src} {
    set hops [lrepeat $n -1]
    lset hops $src 0
    set q [list $src]
    set head 0
    while {$head < [llength $q]} {
        set v [lindex $q $head]
        incr head
        set h [expr {[lindex $hops $v] + 1}]
        foreach {u c} [lindex $adj $v] {
            if {[lindex $hops $u] < 0} { lset hops $u $h; lappend q $u }
        }
    }
    return $hops
}

set dist [dijkstra $adj $n 0]
set hops [bfs $adj $n 0]
foreach v [list [expr {$w - 1}] [expr {$n - $w}] [expr {$n - 1}] [expr {$n / 2 + $w / 2}]] {
    puts "node $v: distance [lindex $dist $v], hops [lindex $hops $v]"
}
set sum 0
foreach d $dist { set sum [expr {($sum * 31 + $d) % 1000000007}] }
puts "checksum $sum"
