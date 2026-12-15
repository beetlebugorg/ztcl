- **Tier 2 compiles a loop with a `return` in its body (#2469).** A search loop such as `for {...} {...} {if {...} {return $i}}` now runs in tier 2. The `return` exits to tier 1, which returns.
<!-- area: JIT -->
