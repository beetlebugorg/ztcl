<!-- area: Core -->
- **A variable trace that ends with a code other than ok fails the read or the write** (#2599), as in Tcl: `break`, `continue`, `return`, and the other codes were ignored. The error has the `-errorcode` of Tcl, `TCL READ VARNAME` or `TCL WRITE VARNAME`, and the error of an `array` trace has the error trace of its script.
