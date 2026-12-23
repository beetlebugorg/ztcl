<!-- area: Core -->
- **`upvar` to a local name with `::` makes a variable of the namespace** (#2599), as in Tcl. Before, the link was a local with that name, which ended with the proc. A link of such a variable to a local of a proc is an error. The errors of `upvar` have the `-errorcode` of Tcl, and a name with `::` counts from the namespace of the level.
