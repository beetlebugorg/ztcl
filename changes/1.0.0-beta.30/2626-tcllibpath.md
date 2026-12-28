<!-- area: Compatibility -->
- **Add the folders of `TCLLIBPATH` to `auto_path` at the start** (#2626), as in tclsh, when the capabilities `env` and `package` are on. `package require` finds the Tcl packages of the system with no change to the program.
