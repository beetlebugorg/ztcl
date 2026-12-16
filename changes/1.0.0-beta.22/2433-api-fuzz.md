- **Compare the commands with tclsh in a check.** `tools/fuzz/api-fuzz.tcl` runs a fixed set of calls of each command of the reference and random calls in ztcl and in tclsh 8.6 and 9.1. The check `api-fuzz` fails on a new difference (#2433).
<!-- area: Core -->
