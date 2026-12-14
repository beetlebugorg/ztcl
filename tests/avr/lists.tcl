# Lists of the AVR subset: lappend, lindex, llength, lset, and foreach,
# with the same output as in Tcl. The compiler gives each list the most
# elements that it can hold.
set squares {}
for {set i 0} {$i < 10} {incr i} {
    lappend squares [expr {$i * $i}]
}
puts "[llength $squares] [lindex $squares 3] [lindex $squares end] [lindex $squares end-1]"

set primes {}
proc prime {n} {
    for {set d 2} {$d * $d <= $n} {incr d} {
        if {$n % $d == 0} { return 0 }
    }
    return 1
}
set limit 50
for {set n 2} {$n < $limit} {incr n} {
    if {[prime $n]} { lappend primes $n }
}
set sum 0
foreach p $primes { incr sum $p }
puts "[llength $primes] primes, sum $sum"

# A list that empties each pass needs room for one pass only.
set row {}
for {set r 1} {$r <= 3} {incr r} {
    set row {}
    for {set c 1} {$c <= 4} {incr c} { lappend row [expr {$r * $c}] }
    foreach x $row { puts -nonewline "$x " }
    puts ""
}

set l [list 5 6 7]
lset l 1 60
lappend l 8 9
foreach x $l { puts -nonewline "$x," }
puts ""

# A proc adds to a global list.
set log {}
proc note {v} {
    global log
    lappend log $v
}
for {set i 0} {$i < 4} {incr i} { note [expr {$i * 10}] }
puts "log [llength $log]: [lindex $log 0] [lindex $log 3]"

# A list from the elements of another.
set evens {}
foreach x $squares {
    if {$x % 2 == 0} { lappend evens $x }
}
puts "evens [llength $evens]"

# foreach over a literal list.
foreach d {3 1 4 1 5} { puts -nonewline $d }
puts ""
