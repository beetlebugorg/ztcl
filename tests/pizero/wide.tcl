# The ints of the Pi have 64 bits, as the ints of Tcl up to 2**63.
set big [expr {1 << 40}]
puts "$big [expr {$big * 1000 / 3}] [expr {-$big >> 7}] [expr {$big % 1000}]"
set f 1
for {set i 1} {$i <= 20} {incr i} {set f [expr {$f * $i}]}
puts "20! = $f"
proc gcd {a b} {
    while {$b != 0} {
        set t [expr {$a % $b}]
        set a $b
        set b $t
    }
    return $a
}
puts "gcd [gcd 1234567890123 9876543210]"
puts "[expr {~0 >> 63}] [expr {(1 << 62) - 1 + (1 << 62)}] [expr {-9223372036854775807 - 1}]"
