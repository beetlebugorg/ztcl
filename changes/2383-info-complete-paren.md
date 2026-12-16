- **In Tcl 9.1, `info complete` of an array index with no close paren gives 0**, as `info complete {word $a(}` does in Tcl 9.1, unless a `"` follows the paren (#2383).
<!-- area: Compatibility -->
