<!-- area: Compatibility -->
- **Fix 40 more results that differed from Tcl** (#2599), in error codes, options, and rare arguments:
  - `return`, `try`, `info`, `trace`, and a read of a missing variable give the error codes and the texts of Tcl. `try` reads its clauses in order, so a `finally` that is not the last clause is an error.
  - `lsearch` takes a prefix of an option, and `-bisect` with `-exact`, `-glob`, or `-regexp` is a plain search. `regexp` and `regsub` read `-start` before the pattern.
  - `binary encode` and `binary decode` count their arguments before they read an option.
