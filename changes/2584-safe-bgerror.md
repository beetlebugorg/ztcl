<!-- area: Fixes -->
- **A background error of a safe child prints nothing**, as in Tcl (#2584). ztcl wrote its trace to stderr. The parent sees the error with an alias `bgerror` in the child, or with `interp bgerror`. A hidden `bgerror` now runs only in a safe interpreter, as in Tcl.
