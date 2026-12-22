- **An alias with an execution trace goes when its target interpreter is deleted.** The alias stayed, and the next call of it read freed memory and could crash the host. It is now an invalid command name, as in Tcl. `interp aliases` also lists an alias with a trace.
<!-- area: Core -->
