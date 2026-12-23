<!-- area: Compatibility -->
- **A backslash in a bracket of a glob pattern is a plain character** (#2599), as in Tcl. `string match {[a\]]} a` is now 0. It applies to each command with a glob pattern, such as `lsearch -glob` and `switch -glob`. After a member matches, the first `]` closes the bracket.
