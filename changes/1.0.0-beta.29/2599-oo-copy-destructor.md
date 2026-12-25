<!-- area: Compatibility -->
- **A copy that a destructor makes of its object runs no destructor** (#2599), as in Tcl. A copy in the namespace of the object made copies until a limit.
- **A destructor that the compute limit stops runs again at the next end of the object** (#2599).
