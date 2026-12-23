<!-- area: Core -->
- **More errors have the `-errorcode` of Tcl** (#2599): a write of an array (`TCL WRITE VARNAME`), the nesting limits (`TCL LIMIT STACK`), `namespace import`, `forget`, and `export`, the map of an ensemble, and a `yield` that cannot suspend. They had `NONE`. `namespace import a` gives the message of Tcl for a pattern with no namespace.
