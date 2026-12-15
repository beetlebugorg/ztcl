- **Tier 2 compiles a loop with a `foreach` inside it, and the loop of `lmap` (#2469).** The state of the inner loop and the list of `lmap` stay in the value stack, and a helper runs them. Before, such a loop stayed in tier 1.
<!-- area: JIT -->
