<!-- area: Core -->
- **Fixes from ztcl#2222.** While the traces of a whole array run, an element access inside them skips the traces of the array, as in `TclCallVarTraces`. An alias into another interpreter makes an error of a `return` with levels left at level 0 (`command returned bad code: 2`).
