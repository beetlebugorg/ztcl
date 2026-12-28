<!-- area: Tools -->
- **`ztcl vet` finds mistakes in Tcl code and runs none of it (#567).** It reports commands that do not exist, calls with a wrong count of arguments, expressions with no braces, variables that a proc never sets or never reads, a `return` that `catch` swallows, and open braces and quotes, each as `FILE:LINE: MESSAGE` or as JSON. The book has a section about it.
