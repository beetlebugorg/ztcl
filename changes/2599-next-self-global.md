<!-- area: Compatibility -->
- **`next`, `nextto`, and `self` are commands only in the code of a method** (#2599), as in Tcl. The first use of TclOO made them in the global namespace, so `info commands` listed them, and `pkg_mkIndex` could add them to the index of a package.
