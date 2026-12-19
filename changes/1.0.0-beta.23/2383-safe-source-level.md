<!-- area: Compatibility -->
- **A file of the Safe Base that ends with `return -level 2` returns from the caller of `source`**, and in Tcl 9 the error trace of `encoding` in a safe interp has no line for the hidden call, as in Tcl (#2383).
