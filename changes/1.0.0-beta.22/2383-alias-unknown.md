<!-- area: Compatibility -->
- **The unknown handler of a missing alias target runs at the global level.** When an alias names a command that does not exist, `auto_load` now gets the global command, as in Tcl, and not a command of the namespace of the caller.
