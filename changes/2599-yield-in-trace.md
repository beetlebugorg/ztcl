<!-- area: Core -->
- **`yield` in the script of a trace fails with `cannot yield: C stack busy`** (#2599), as in Tcl. Before, it stopped the coroutine in the trace, and a later use of the traced variable could read freed memory.
