<!-- area: Compatibility -->
- **Fix the text that `expr` gives for a constant** (#2599). A constant in parentheses keeps its text, so `(0x10)` gives `0x10`, as in Tcl. A list of one word gives a number: `[list 0x10]` gives `16`.
