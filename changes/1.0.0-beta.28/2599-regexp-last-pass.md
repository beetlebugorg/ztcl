<!-- area: Core -->
- **A group with a quantifier such as `+` or `{2,}` has the text that Tcl gives it** (#2599): `regexp -inline {(a+)+} aa` gives `aa a`. It gave `aa aa`, and `{(a+)+\1b}` did not find the leftmost match.
