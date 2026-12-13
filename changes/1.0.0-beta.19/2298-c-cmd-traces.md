- **C command and execution traces with no hidden command** (#2298): a command trace (`Tcl_TraceCommand`) and an execution trace (`Tcl_CreateObjTrace`, `Tcl_CreateTrace`) of a C package call their C proc with no hidden command `::tcl::cext::ctraceN` or `etraceN`. `trace info command` does not list a command trace of C, as in Tcl.
<!-- area: Compatibility -->
