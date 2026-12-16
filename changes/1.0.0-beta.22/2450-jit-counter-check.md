- **Tier 2 of the JIT drops the overflow check of a loop counter that cannot overflow** (#2450): in a loop such as `for {set i 0} {$i < $n} {incr i}` with integers, where `incr i` is the only write of `i` and the loop calls no helper, the add of the counter has no check.
<!-- area: JIT -->
