- **Tier 2 keeps linked integers and doubles in registers (#2469).** A slot that `upvar`, `global`, or `variable` links to a plain cell of an integer or a double now gets a register in a tier 2 loop. Before, such a slot stayed in its cell, and each use called a helper. Two slots that reach one cell stay in their cells.
<!-- area: JIT -->
