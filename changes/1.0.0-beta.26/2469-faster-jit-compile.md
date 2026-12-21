- **The JIT compiles faster on x86-64 (#2469).** The encoder of x86-64 makes each instruction with no call, so a compile of tier 1 code uses about 25 % fewer instructions for Tcl procs and about 33 % fewer for the functions of a wasm module. The machine code does not change.
<!-- area: JIT -->
