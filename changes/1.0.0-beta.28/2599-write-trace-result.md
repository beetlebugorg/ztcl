<!-- area: Core -->
- **The result of a write is the value after the write traces** (#2599), as in Tcl. `set`, `incr`, `append`, and `lappend` gave the value from before the traces when a trace removed itself. `lset`, `ledit`, and `dict set`, `unset`, `incr`, `append`, and `lappend` gave it with each write trace.
