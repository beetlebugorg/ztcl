- **Fixed:** The tcltest of the suite runner gives the errors of tcltest for a bad `-match` mode and a `customMatch` script that is not complete, fails a test whose match command gives no boolean, and writes the report of a failed test in the body of another test to the output of the outer test. The Tcl 9.1 `tcltest.test` goes from 108 to 122 tests (#2383).
<!-- area: Tools -->
