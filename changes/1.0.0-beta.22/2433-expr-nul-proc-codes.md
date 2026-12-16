- **Match two more errors of Tcl.** The excerpt of an `expr` error counts a NUL as two bytes, as Tcl does, and a bad argument of `proc` has the error code `TCL OPERATION PROC FORMALARGUMENTFORMAT` (#2433).
<!-- area: Core -->
