<!-- area: Core -->
- **A namespace that a script deletes while it runs keeps its commands until the script leaves it, as in Tcl.** The script can still call them and make procs there, while the full name of the namespace finds nothing. The commands go, with their delete traces, when the last frame in the namespace ends (tailcall-14.1).
