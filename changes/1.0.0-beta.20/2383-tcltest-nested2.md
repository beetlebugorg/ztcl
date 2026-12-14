- **Fixed:** In the tcltest of the suite runner, a test in a test that checks its output writes to the output of the outer test, and the report of a failed test names a wrong return code, as tcltest does. The Tcl 9.1 `tcltest.test` goes from 122 to 125 tests (#2383).
<!-- area: Tools -->
