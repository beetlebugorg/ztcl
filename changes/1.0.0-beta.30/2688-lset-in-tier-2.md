<!-- area: JIT -->
- **A loop that writes a list with `lset` is about twice as fast in tier 2 of the JIT** (#2688). Tier 2 writes an item of a list that the variable owns in place, as tier 1 does, and calls the helper only for the other cases. Before, such a loop ran at half the speed of tier 1 alone.
