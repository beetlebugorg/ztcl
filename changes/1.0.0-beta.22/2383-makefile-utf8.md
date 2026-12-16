<!-- area: Tests -->
- **The `makeFile` of the suite writes UTF-8 in Tcl 9 mode** (#2383): as tcltest of Tcl 9 does, so a test file with a non-ASCII character reads back under `LANG=C`.
