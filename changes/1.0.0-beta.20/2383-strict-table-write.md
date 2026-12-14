- **Fixed:** With `--tcl 9.1`, a channel in a table encoding, such as ascii, writes with its `-profile`: with strict, a character with no byte is an error of `puts` and `fcopy`, as in Tcl 9 (#2383).
<!-- area: Compatibility -->
