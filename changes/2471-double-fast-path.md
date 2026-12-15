- **The arithmetic of doubles is faster in the interpreter** (#2471): `+`, `-`, `*`, `/`, and the compares of two doubles, or of a double and an integer, run in the loop of the bytecode with no call to the general operator. With the JIT off, `bench/dsum.tcl` takes about half the time.
<!-- area: Core -->
