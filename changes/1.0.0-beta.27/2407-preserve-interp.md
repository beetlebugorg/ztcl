- **libztcl keeps an interpreter that `Tcl_Preserve` holds** until the last `Tcl_Release` after `Tcl_DeleteInterp`, and `Tcl_InterpDeleted` gives 1 in that time, as in Tcl. It freed the interpreter at once (#2407).
<!-- area: Compatibility -->
