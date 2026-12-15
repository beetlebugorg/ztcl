# The math of 16-bit ints: the division of Tcl, shifts, and compares.
proc collatz {n} {
    set steps 0
    while {$n != 1} {
        if {$n % 2 == 0} {set n [expr {$n / 2}]} else {set n [expr {3 * $n + 1}]}
        incr steps
    }
    return $steps
}
foreach v {-7 7 -32768 32767 100} {
    puts "$v: [expr {$v / 3}] [expr {$v % 3}] [expr {$v / -3}] [expr {$v % -3}] [expr {$v >> 3}] [expr {$v < 0}]"
}
puts "collatz 27: [collatz 27]"
puts "[expr {min(5, -5, 0)}] [expr {max(5, -5, 0)}] [expr {abs(-32767)}]"
