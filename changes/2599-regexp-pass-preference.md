<!-- area: Core -->
- **The body of a quantifier gives the length of each pass in `regexp`** (#2599), as in Tcl: `regexp -inline {^(a+)*?$} aaa` gives `aaa aaa`. It gave `aaa a`, because the passes followed the quantifier.
