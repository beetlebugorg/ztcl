- **A loop at the top level of a program runs in the JIT** (#629): a script with a `for`, `while`, `foreach`, or `lmap` command compiles at its first run. Before, a script of one run stayed on the general path, so the loop of a program ran each pass there.
<!-- area: JIT -->
