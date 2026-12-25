<!-- area: Compatibility -->
- **Fix three results of file paths on Windows that differed from Tcl** (#2612). `file split c:/c:d` gives `c:/ ./c:d`, so a name with a colon inside a path stays a name, and `file join` gives the path back. `file join c: d` gives `c:d`. `glob -types hidden` goes by the hidden flag of each file, and a name with a dot first is no hidden file there.
