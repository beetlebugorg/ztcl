- **`tcl::process` on Windows:** Tcl 9.1 has `tcl::process` on Windows too, for the processes of `exec ... &` and `open |`: `list`, `status`, `purge`, and `autopurge`. An exit code with the high bit, such as the one of `exit -1`, is `child killed: unknown signal`, as in Tcl.
<!-- area: Platforms -->
