<!-- area: Platforms -->
- **`file normalize` on Windows gives the long name of a short name** (#2612), as tclsh does: `C:/PROGRA~1` gives `C:/Program Files`. ztcl kept the short name, so one folder had two names. When TEMP was a short name, as on the runners of GitHub, a child process did not find the files of its parent, and 143 tests of the Tcl suite failed there.
