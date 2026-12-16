- **The JIT compiles a loop again after its exits** (#2447): a tier 2 loop that a guard drops after 8 exits, or whose compile fails, compiles again with the kinds of its cells at that time, after a wait of 128 passes that grows 4 times at each try. After 4 more tries it stays in tier 1.
<!-- area: JIT -->
