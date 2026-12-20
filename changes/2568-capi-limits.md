<!-- area: Compatibility -->
- libztcl: `Tcl_LimitSetCommands` and `Tcl_LimitSetTime` now stop a long
  eval of the root interp, with the error code `TCL LIMIT COMMANDS` or
  `TCL LIMIT TIME`, and run the limit handlers (#2568).
