<!-- area: Embedding -->
- **`Tcl_DeleteInterp` runs the delete procs of the commands** (#2602): in libztcl and in a C package, the delete proc of a command ran only for a delete of the command, not when its interpreter went. The client data stayed in memory, such as a Python function of tkinter. The interpreter counts as deleted then, and each eval in it fails, as in Tcl.
