<!-- area: Compatibility -->
- **A command, a variable, or an object that a script makes in its deleted namespace ends with the script** (#2599), as in Tcl. It stayed, and the namespace came back. The full name of such a namespace finds nothing, and `namespace eval` with the full name makes a new one.
