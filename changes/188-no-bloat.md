<!-- area: Tools -->
- **A check of the dependencies, the sizes, and the start** (#188): `tools/bloat.tcl` compares the packages and their licenses, the dynamic libraries of each program, the size of each file of a release, and the instructions of the start with the list `ci/bloat.txt`. It fails when one is not in the list or is over its budget.
