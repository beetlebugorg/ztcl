- **`clock scan` of Tcl 9.1 checks the years:** a year and an ISO year that differ fail with `ambiguous year`, the ISO year is checked first, and `%C` alone is no year. `%EJ` or `%Ej` and `%s` take the last one. The messages of a bad option and of `wrong # args` name `-validate` as Tcl 9.1 does (#2383).
<!-- area: Compatibility -->
