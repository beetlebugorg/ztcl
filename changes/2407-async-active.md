- **Async handlers and `Tcl_InterpActive` in libztcl**: a marked handler of `Tcl_AsyncCreate` runs after an eval of C, as in Tcl, and `Tcl_InterpActive` gives 1 inside a command of a top-level script (#2407).
<!-- area: Compatibility -->
