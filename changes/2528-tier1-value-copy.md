- **Tier 1 copies a value with one 16-byte store**: on x86-64, a helper of the JIT read a value that tier 1 wrote with two 8-byte stores, and the CPU then waits for the stores before the load. A loop of `expr` with `sqrt` in a proc ran in tier 1 slower than in the interpreter, and now runs faster (#2528).
<!-- area: JIT -->
