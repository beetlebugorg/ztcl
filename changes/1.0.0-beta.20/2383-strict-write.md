- **Fixed:** With `--tcl 9.1`, a character above U+00FF to a channel with `-translation binary` is an error (a channel in iso8859-1 by its encoding writes `?`) of the profile strict, also in `fcopy`, as in Tcl 9 (#2383).
<!-- area: Compatibility -->
