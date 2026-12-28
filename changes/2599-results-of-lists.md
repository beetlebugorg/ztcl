<!-- area: Compatibility -->
- **Fix the results of five list commands that differed from Tcl** (#2599). `lsearch -subindices` with no match gives the path of `-index`. In 8.6, `linsert` with `e` or `en` counts from the end. `lreverse`, `dict remove`, and `dict update` keep the text of a value that they do not change.
