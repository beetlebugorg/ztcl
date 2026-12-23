<!-- area: Core -->
- **`info exists` runs the read traces of the variable** (#2599), as in Tcl. A read trace can make a variable at its first use, and `info exists` gave 0 for such a variable.
