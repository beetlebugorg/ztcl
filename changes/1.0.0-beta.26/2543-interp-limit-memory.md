- **`interp limit PATH memory`**: a parent sets the most bytes of the heap pages that a child and its own children hold, counted for each interpreter, with `-value`, `-command`, and `-granularity` as for the other limits. Past it, the child stops with `memory limit exceeded` and the error code `TCL LIMIT MEMORY`.
<!-- area: Core -->
