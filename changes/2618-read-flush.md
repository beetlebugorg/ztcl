<!-- area: Compatibility -->
- **A script that writes to a two-way pipe or a socket and then waits for the answer needs `flush` or `-buffering line`**, as in Tcl (#2618). `gets` and `read` on such a channel wrote its buffered output first, so a script with no `flush` worked, and now it waits. Tcl keeps the output in the buffer until a flush. A read of a file still sees the output before it.
