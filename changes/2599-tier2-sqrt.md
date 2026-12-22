<!-- area: JIT -->
- **`sqrt` of a negative variable in a hot loop fails as in Tcl** (#2599). Before, tier 2 of the JIT could give the root of an old value with no error.
