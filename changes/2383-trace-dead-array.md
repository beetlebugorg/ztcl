<!-- area: Compatibility -->
- **An unset of a traced array ends the links to its elements:** after `unset` of an array with a trace, a variable of `upvar` to one of its elements gives "upvar refers to element in deleted array", as in Tcl.
