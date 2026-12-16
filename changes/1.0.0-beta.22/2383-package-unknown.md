<!-- area: Compatibility -->
- **package unknown in Tcl 9:** the script gets the requirement `0-` when `package require` gives no version, a code other than ok or error is the error `bad return code: N`, and the trace of an error names the script. The lines of an `ifneeded` script count from its start.
