# Are We Fast Yet: Sieve. The sieve of Eratosthenes on a list of 5000
# flags. The result is the count of primes up to 5000, 669 for each run.
# A port of Sieve of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1000}]

proc sieve {flagsVar size} {
    upvar 1 $flagsVar flags
    set primeCount 0
    for {set i 2} {$i <= $size} {incr i} {
        if {[lindex $flags [expr {$i - 1}]]} {
            incr primeCount
            for {set k [expr {$i + $i}]} {$k <= $size} {incr k $i} {
                lset flags [expr {$k - 1}] 0
            }
        }
    }
    return $primeCount
}

proc benchmark {} {
    set flags [lrepeat 5000 1]
    sieve flags 5000
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 669} { error "Sieve: wrong result $result" }
}
puts "Sieve $result ok"
