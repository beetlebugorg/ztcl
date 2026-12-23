<!-- area: JIT -->
- **Double arithmetic in the JIT counts the compute units of the interpreter** (#2528). On x86-64, tier 1 counted some units two times when a command followed `+`, `-`, `*`, or `/` of a double in the same expression.
