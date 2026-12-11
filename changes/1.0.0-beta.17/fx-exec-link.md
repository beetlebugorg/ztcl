- **Fixed:** on Windows a program of `exec` that is a link gets the path of the link as the first word of its command line, as in Tcl: a link `tclsh8.6` to the `ztcl` program acts as tclsh 8.6. The final path of the link stays the one that runs and that the checks see.
<!-- area: Compatibility -->
