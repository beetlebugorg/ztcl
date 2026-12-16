- **Tier 2 runs small procs inline** (#2449): on x86-64, a hot loop that calls a proc whose body is a few integer operations on its arguments runs the body in its own code, with no frame and no call. A changed, renamed, or traced proc, and an overflow, send the call back to the interpreter.
<!-- area: JIT -->
