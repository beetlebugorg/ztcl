<!-- area: Compatibility -->
- **A proc or a method keeps the commands and the variables of its namespace when a command that it calls deletes the namespace** (#2599), as in Tcl. Only a script that deleted its own namespace kept them.
