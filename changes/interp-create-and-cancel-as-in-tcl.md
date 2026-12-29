<!-- area: Compatibility -->
- **`interp create` and `interp cancel -unwind` give the errors of Tcl in two more cases.** `interp create {a b}` with no interpreter `a` names the parent `a` and not the whole path, with the error code `TCL LOOKUP INTERP a`. An `interp cancel -unwind` of an interpreter that runs no script now ends each later `interp eval` in it, and not only the first one.
