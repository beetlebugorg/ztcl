- **A release of a held value takes constant time** (ztcl#2373). `Interp.hold` keeps each value one time with a count, in a table. Before, `Interp.release` searched the list of holds in a line, so a C package that kept many objects was slow.
<!-- area: Core -->
