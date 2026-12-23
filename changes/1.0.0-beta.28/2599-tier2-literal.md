<!-- area: JIT -->
- **A hot loop can compare a double with a literal integer above 2^53** (#2599), such as `$x < 9007199254740993`. Before, tier 2 of the JIT compiled the loop wrong. The programs of the releases 1.0.0-beta.22 to 1.0.0-beta.27 could give a wrong answer with no error, and a build with safety checks stopped. With such a release, run with `--no-jit-tier2`.
