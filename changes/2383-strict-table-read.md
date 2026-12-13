- **Fixed:** With `--tcl 9.1`, a channel in a table encoding, such as ascii, reads with its `-profile`: with strict, a byte with no character is an error of `read`, `gets`, and `fcopy`, with the text before it as `-data`, as in Tcl 9 (#2383).
<!-- area: Compatibility -->
