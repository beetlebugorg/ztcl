<!-- area: Fixes -->
- **A flag of `ztcl` with a value that is no number says so**: `ztcl --mem 32M app.tcl` ended with the exit code 1 and no output. It now prints `ztcl: --mem needs a whole number: "32M"` and ends with 2, as for an unknown flag.
