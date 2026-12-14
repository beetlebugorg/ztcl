# Integer arithmetic with the rules of Tcl: the division rounds down,
# and the remainder has the sign of the divisor.
for {set a -9} {$a <= 9} {incr a 3} {
    for {set b -4} {$b <= 4} {incr b} {
        if {$b == 0} continue
        puts -nonewline "[expr {$a / $b}] [expr {$a % $b}] "
    }
    puts ""
}
puts "[expr {1 << 30}] [expr {-1 >> 31}] [expr {0x7fffffff >> 3}] [expr {~0}]"
puts "[expr {max(3, -7, 12)}] [expr {min(3, -7, 12)}] [expr {abs(-2147483647)}]"
puts "[expr {3 > 2 && 2 > 1}] [expr {0 || 0}] [expr {!5}] [expr {5 ? 1 : 2}]"
