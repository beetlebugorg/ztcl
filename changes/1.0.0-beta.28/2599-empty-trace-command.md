<!-- area: Core -->
- **A variable trace or a command trace with an empty command runs no script** (#2599), as in Tcl. Before, the words of the trace ran as a command, so `trace add variable v read {}` made each read of `v` fail.
