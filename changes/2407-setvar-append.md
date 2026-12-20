- **libztcl appends with `TCL_APPEND_VALUE` and `TCL_LIST_ELEMENT`** in `Tcl_SetVar`, `Tcl_SetVar2`, `Tcl_SetVar2Ex`, and `Tcl_ObjSetVar2`, as Tcl does. It set the variable to the new value (#2407).
<!-- area: Compatibility -->
