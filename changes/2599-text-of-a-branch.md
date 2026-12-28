<!-- area: Compatibility -->
- **Fix the text that `expr` gives for a constant in a branch of `?:`** (#2599). `1 + 2 ? 1.50 : -5` gives `1.50`, as in Tcl, when the condition and the other branch end with an operator. `expr $e` with `(0x10)` in `e` gives `16`, and the error of an integer operator names a double as the script has it: `5 % 1e3` names `1e3`.
