<!-- area: Core -->
- **Tier 2 of the JIT drops the bounds check of `lindex $l $i` with the counter of a counted loop as the index** (#2450): when the loop bound is at most the length of the list, which the entry of the loop checks one time, and the loop writes neither the list nor the bound, the index is in range.
