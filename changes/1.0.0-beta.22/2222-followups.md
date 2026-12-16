- **A nested `source` of the main script, and loops that catch `break`** (#2222): the `ztcl` program as tclsh takes the name of the main file away on its first `source`, so a nested `source` of the same file passes `break` and `continue` on as Tcl does. A loop that catches `break` or `continue` clears the command of the trace.
<!-- area: Compatibility -->
