<!-- area: Core -->
- **The bound `{m,m}` of a regular expression has its own preference** (#2599), as in Tcl: `regexp -inline {(?:a+){1,1}?b+?} abbb` gives `ab`. It gave `abbb`.
