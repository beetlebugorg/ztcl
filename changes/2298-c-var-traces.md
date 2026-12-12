- **C variable traces with no hidden command** (#2298): a variable trace of a C package (`Tcl_TraceVar2`) calls its C proc with no script and no hidden command `::tcl::cext::traceN`. `trace info variable` does not list it, as in Tcl.
<!-- area: Compatibility -->
