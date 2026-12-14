# Procs, recursion, globals, and fixed arrays.

namespace import ztcl::board::*
ztcl::board::array primes 50
set count 0
proc isPrime {n} {
    if {$n < 2} { return 0 }
    for {set d 2} {$d * $d <= $n} {incr d} {
        if {$n % $d == 0} { return 0 }
    }
    return 1
}
proc collect {limit} {
    global primes count
    for {set n 2} {$n < $limit && $count < 50} {incr n} {
        if {[isPrime $n]} {
            set primes($count) $n
            incr count
        }
    }
}
proc hanoi {n} {
    if {$n == 0} { return 0 }
    return [expr {2 * [hanoi [expr {$n - 1}]] + 1}]
}
collect 100
puts "$count primes below 100, the last $primes([expr {$count - 1}])"
puts "hanoi 20: [hanoi 20]"
