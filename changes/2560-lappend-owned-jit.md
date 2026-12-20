- **Faster lappend in loops of the JIT**: tier 2 appends inline to a list that its variable owns when the result goes nowhere, in place of a call of the interpreter for each item. `bench/nested.tcl` runs in 40% less time.
<!-- area: JIT -->
