<!-- area: Compatibility -->
- **Fix many results that differed from Tcl** (#2599), in error codes, options, and rare arguments:
  - `return`, `try`, `info`, `trace`, and a read of a missing variable give the error codes and the texts of Tcl. `try` reads its clauses in order, so a `finally` that is not the last clause is an error.
  - `lsearch` takes a prefix of an option, and `-bisect` with `-exact`, `-glob`, or `-regexp` is a plain search. `regexp` and `regsub` read `-start` before the pattern.
  - `binary encode` and `binary decode` count their arguments before they read an option.
  - A path such as `nope/..` or `a.txt/.` fails when the name before the dot is no folder. `glob` gives a link whose target is missing, and takes an empty `-directory`. `file nativename` and `file system` agree with Tcl.
  - `exec` gives the error codes of Tcl, and a program of `exec` ends when it writes to a closed pipe. **`2>@1` must be the last word, as in Tcl:** `exec prog 2>@1 < file` is an error now, and `exec prog < file 2>@1` is right.
  - The handler of `interp bgerror` gets the result and the line of the event. `interp cancel` on its own interpreter stops at the command itself. `interp` checks its count of words before the path.
  - `info object` and `info class` count their words before they look for the object, and `info object methods` takes `-localprivate` and a prefix of an option. `oo::copy` and `oo::class new` give the errors of Tcl.
  - `info level 0` in a coroutine shows the word as written. `namespace eval ::` has a level of its own. `info vars a::*` in a namespace looks only below that namespace.
