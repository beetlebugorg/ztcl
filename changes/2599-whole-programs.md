<!-- area: Compatibility -->
- **Fix the error codes and lines that whole programs met**: an unknown
  subcommand of `info`, `namespace`, `clock`, and `file` has the code
  `TCL LOOKUP SUBCOMMAND` with the word, an error in an arm of `switch`
  has its own line, and a command whose word failed is in `errorInfo`
  only where Tcl puts it (#2599).
