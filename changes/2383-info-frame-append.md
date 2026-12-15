<!-- area: Core -->
- **`info frame` after `append` to a literal script** (#2383): a script that a proc builds with `append` from a braced literal and runs with `uplevel` gives the line of a command after a backslash-newline as Tcl 9.1 does.
