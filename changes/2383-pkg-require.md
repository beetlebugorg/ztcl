- **Fixed:** With `--tcl 9.1`, `package require` gives the error of a failed `ifneeded` script as it is, with the script in the trace, finds a circular dependency, and treats `return` in the script as a bad return code, as Tcl 9.1 does (#2383).
<!-- area: Compatibility -->
