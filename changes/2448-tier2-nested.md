- **Compile nested loops in tier 2.** An outer loop with inner `for`, `while`, or `foreach` loops compiles as one region, so its passes no longer enter the inner loop from tier 1 (#2448).
<!-- area: JIT -->
