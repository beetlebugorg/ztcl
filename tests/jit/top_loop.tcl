# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: loops at the top level, which tier 2 runs with the
# cells it finds by name at each entry (#629). A trace on a loop
# variable, a variable that the loop makes, a change of kind, links of
# `upvar` and `global`, and a loop of `namespace eval`.

# A plain loop.
set sum 0
for {set i 0} {$i < 20000} {incr i} { set sum [expr {$sum + $i * 2}] }
puts "plain $sum $i"

# A double.
set r 0.0
for {set i 0} {$i < 5000} {incr i} { set r [expr {$r + sqrt($i)}] }
puts "double [format %.6f $r]"

# A write trace on a variable of the loop.
set hits 0
proc onWrite {args} { incr ::hits }
set t 0
trace add variable t write onWrite
for {set i 0} {$i < 3000} {incr i} { set t [expr {$t + 1}] }
trace remove variable t write onWrite
puts "trace $t $hits"

# A read trace on the bound.
set reads 0
proc onRead {args} { incr ::reads }
set n 2000
trace add variable n read onRead
set c 0
for {set i 0} {$i < $n} {incr i} { incr c }
trace remove variable n read onRead
puts "read $c $reads"

# A variable that the loop makes: the first entry finds no cell.
unset -nocomplain made
for {set j 0} {$j < 4} {incr j} {
    for {set i 0} {$i < 3000} {incr i} {
        if {$i == 1500 && ![info exists made]} { set made 0 }
        if {[info exists made]} { set made [expr {$made + 1}] }
    }
}
puts "made $made"

# A scalar that becomes an array between two runs of a loop, and back.
foreach round {1 2 3} {
    unset -nocomplain k
    if {$round == 2} { set k(x) 1 } else { set k 0 }
    set err ""
    catch { for {set i 0} {$i < 2000} {incr i} { set k [expr {$k + 1}] } } err
    puts "kind $round [info exists k] [array exists k] $err"
}

# Two names of one cell: `upvar` at the top level, and `global`.
set base 0
upvar 0 base alias
for {set i 0} {$i < 2500} {incr i} { incr base; set alias [expr {$alias + 1}] }
puts "upvar $base $alias"
proc viaGlobal {} {
    global g
    for {set i 0} {$i < 2500} {incr i} { set g [expr {$g + 3}] }
}
set g 0
viaGlobal
for {set i 0} {$i < 2500} {incr i} { set g [expr {$g - 1}] }
puts "global $g"

# A loop of `namespace eval`, with a namespace variable and a global.
namespace eval ns {
    variable acc 0
    for {set i 0} {$i < 4000} {incr i} { set acc [expr {$acc + $i}] }
    set ::fromns $acc
}
puts "namespace $ns::acc $fromns"

# An error in the loop: the variables keep their values at the stop.
set x 0
catch { for {set i 0} {$i < 5000} {incr i} { set x [expr {$x + 1}]; if {$i == 3333} { error stop } } } msg
puts "error $msg $x $i"
