<!-- area: Compatibility -->
- **Fix the order of `eq`, `ne`, `in`, and `ni` beside `==` and `!=`** (#2599). All six have the same rank and go from left to right, as in Tcl 8.6 and 9.1. So `"b" eq "a" == 0` gives 1, and it gave 0.
