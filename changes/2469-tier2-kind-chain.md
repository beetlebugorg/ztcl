- **Tier 2 compiles a loop where the kind of one slot moves to the next (#2469).** In a loop such as `set c $b; set b $a; set a 0.5`, the plan of tier 2 runs again for each slot of the chain. Before, it gave up after two runs.
<!-- area: JIT -->
