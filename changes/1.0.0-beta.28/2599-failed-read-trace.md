<!-- area: Core -->
- **A read trace that fails gives `incr`, `lappend`, `dict set`, and the other `dict` commands that write no value to start from** (#2599), as in Tcl. Before, the command failed. `lappend a(x) 1` in a proc runs no read trace, as for a scalar.
