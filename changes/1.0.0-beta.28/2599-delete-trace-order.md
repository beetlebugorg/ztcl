<!-- area: Core -->
- **The `delete` traces of a command run before `rename c {}` deletes it** (#2599), as in Tcl. A trace can call the command, and a command that a trace makes with the same name stays.
