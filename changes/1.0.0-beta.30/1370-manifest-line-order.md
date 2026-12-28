- **A program of `ztcl build` checks the order of the lines of its manifest** (#1370). A repeated line, a line out of the order of `ztcl build`, or an `exec_timeout` that is no number stops the program with status 70. Programs of earlier releases stay valid.
<!-- area: Tools -->
