<!-- area: Core -->
- **An execution trace that ends with a code other than ok gives this code to the caller of the command** (#2599), as in Tcl. The codes `break`, `continue`, and `return` were dropped, and an error lost its `-errorcode`. An `enter` trace that deletes the command gives the error of an unknown command. A `leave` trace after another one gets the result of the first script.
