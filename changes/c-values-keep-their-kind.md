<!-- area: Compatibility -->
- **Set a global variable from C also while a procedure runs.** `Tcl_SetVar2Ex` and `Tcl_GetVar2Ex` used the local variable of the procedure and not the global one of `TCL_GLOBAL_ONLY`. In Python, `StringVar.set` in a callback of a procedure lost its value. A trace now gets the name of the variable as the program gave it.
- **Keep the kind of a value between Tcl and C.** A byte array goes to C as a byte array and comes back as one, so Python gets `bytes`. A word of a command that a script reads as a number stays the text or the number that C gave.
- **Refuse `1.0` in `Tcl_GetBool`.** It takes no number but 0 and 1, as in Tcl.
