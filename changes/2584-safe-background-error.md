<!-- area: Fixes -->
- **Fix a background error of a safe child that went to stderr.** It writes nothing now, as in Tcl. A `bgerror` of the child still gets it.
