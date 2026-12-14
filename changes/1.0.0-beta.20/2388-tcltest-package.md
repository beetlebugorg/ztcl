- **`package require tcltest` works in a file of `ztcl test`** (#2388): the tcltest of `ztcl test` provides the package tcltest, version 2.6.0 with Tcl 9 and 2.5.9 with Tcl 8.6, as the tcltest of tclsh. Before, a test file that started with `package require tcltest` failed.
<!-- area: Tools -->
