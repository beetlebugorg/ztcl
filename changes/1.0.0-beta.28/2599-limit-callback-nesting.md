<!-- area: Core -->
- **The `-command` of `interp limit` does not run in itself** (#2599). A callback that ran a command in the child over its limit started the callback again, many levels deep. The command now fails with `command count limit exceeded`, as in Tcl.
