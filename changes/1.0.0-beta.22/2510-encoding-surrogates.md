<!-- area: Compatibility -->
- **encoding:** in Tcl 9.1 mode, `-profile tcl8` keeps each surrogate half of UTF-8 and UTF-32 a character of its own, and `encoding convertto utf-8` gives a bad byte of a string as its character of cp1252, as Tcl 9.1 does (#2510).
