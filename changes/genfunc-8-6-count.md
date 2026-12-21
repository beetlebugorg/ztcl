- **A `TCL_ARGV_GENFUNC` handler of a C package counts the words it used in the API of Tcl 8.6.** With the API of 8.6, `Tcl_ParseArgsObjv` now takes the return of the handler as the count of the words used, as tclsh 8.6 does. The API of Tcl 9 keeps the count of the words left.
<!-- area: Compatibility -->
