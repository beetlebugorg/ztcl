<!-- area: Compatibility -->
- **Fix a back reference to a group that did not match** (#2599): it matches nothing, as in Tcl. `(?:(a)|b)\1` matched `b` before. A prefix of `-nocase`, such as `-noc`, counts only in a call with the literal name `regexp`.
