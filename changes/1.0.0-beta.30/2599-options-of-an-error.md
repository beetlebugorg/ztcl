<!-- area: Compatibility -->
- **Fix the options of `return` in the dict of `catch` and `try`** (#2599). An option such as `-zz 1` stays with an error, a break, a continue, and other codes, and the keys have the order of Tcl. `-errorstack` gets the steps "CALL" and "UP" also when a script gave the stack.
- **Fix an error with the trace of an older one:** after a caught `return -code error -errorinfo TEXT`, the next error began its trace with TEXT.
