<!-- area: Compatibility -->
- **The trace of an error names the right line for a call inside an expression.** For `expr {[f] + 1}` or `if {[f]} ...` in a proc, `errorInfo` said `line 1` for a failed `f`. Now it gives the line of the call, as tclsh does.
