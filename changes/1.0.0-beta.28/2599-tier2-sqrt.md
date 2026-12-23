<!-- area: JIT -->
- **`sqrt` of a negative variable in a hot loop fails as in Tcl** (#2599). Before, tier 2 of the JIT could give the root of an old value with no error. The releases 1.0.0-beta.4 to 1.0.0-beta.27 have the fault. With such a release, run with `--no-jit-tier2`.
