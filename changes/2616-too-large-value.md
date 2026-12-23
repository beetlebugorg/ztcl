<!-- area: Core -->
- **A value that is too large no longer ends the program** (#2616): the string of a list of `lseq` with more than 16,777,216 items ended the program, also from a child interpreter and inside `catch`. It is an error now, `max length of a Tcl list exceeded`, and a script can catch it. Each other command that finds a value too large gives such an error too, `not enough memory`.
- **`ztcl --tclsh` tells when the memory ran out** (#2616): it wrote nothing and gave the exit code 0. Now it writes `out of memory` and gives 1.
