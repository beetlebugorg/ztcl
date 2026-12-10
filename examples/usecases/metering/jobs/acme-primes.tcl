# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Tenant acme: count the primes below 20,000 with a sieve.
set n 20000
set sieve [lrepeat $n 1]
set count 0
for {set i 2} {$i < $n} {incr i} {
    if {[lindex $sieve $i]} {
        incr count
        for {set j [expr {$i * $i}]} {$j < $n} {incr j $i} { lset sieve $j 0 }
    }
}
set count
