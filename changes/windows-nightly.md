- **The Tcl 9.1 suite runs on Windows each night.** The workflow Windows nightly runs it with the records of each test, and compares them with the night before: it fails only on a test that passed there and fails now, or that no longer runs. `tools/suite/new-fails.tcl` makes the compare.
<!-- area: Tools -->
