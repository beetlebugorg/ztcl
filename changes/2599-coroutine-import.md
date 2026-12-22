<!-- area: Core -->
- **The end of a coroutine removes each name of its command** (#2599): an import of the command, and a name from `interp hide`, stayed after the end, and a call of one stopped the program. The call now gives the error `invalid command name "NAME"`, as in Tcl.
