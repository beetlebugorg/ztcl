<!-- area: Fixes -->
- **Fix a crash of the JIT in a `while` loop that compares two values of which one has no register** (x86-64). The test `simulation::random` of tcllib ran into it: a Debug program stopped, and in a release program the compare could read a wrong register.
