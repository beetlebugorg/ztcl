<!-- area: Core -->
- **The result of a write is the value after the write traces** (#2599), as in Tcl. `set`, `incr`, `append`, and `lappend` gave the value from before the traces when a trace removed itself.
