<!-- area: Core -->
- **`trace add variable`, `upvar`, and `namespace upvar` fail for a variable of a namespace that does not exist** (#2599), with the error and the `-errorcode` of Tcl. Before, they made a variable that no command could find.
