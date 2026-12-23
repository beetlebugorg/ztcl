<!-- area: Core -->
- **A forward of TclOO that reaches itself is an error** (#2599): `forward k my k` used the full native stack and stopped the program. It now gives the error `too many nested evaluations (infinite loop?)`, as in Tcl. A coroutine that waits in a script of `eval` no longer adds a level to the recursion limit of the script that made it.
