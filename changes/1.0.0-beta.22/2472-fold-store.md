- **The interpreter runs `set x [expr {$a op $b}]` in one step** (#2472): when the operator gives an integer, the result goes to the variable with no write to the value stack. With the JIT off, `bench/sum.tcl` takes 18% less time.
<!-- area: Core -->
