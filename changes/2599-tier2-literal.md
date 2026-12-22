<!-- area: JIT -->
- **A hot loop can compare a double with a literal integer above 2^53** (#2599), such as `$x < 9007199254740993`. Before, tier 2 of the JIT stopped the host program when it compiled the loop.
