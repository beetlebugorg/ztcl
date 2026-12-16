<!-- area: Compatibility -->
- **`interp recursionlimit` raises the nesting limit too** (#2508): the limit of nested scripts is at least twice the recursion limit, so a command substitution near the recursion limit runs, as in Tcl (stack-3.1). The limit of the native stack stays.
