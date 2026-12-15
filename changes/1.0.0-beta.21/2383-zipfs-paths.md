- **zipfs paths as in Tcl 9.1:** `file owned` gives 1 on each path of zipfs, `glob -dir .` in a folder of zipfs keeps the `./` of each name, and `zipfs mount` gives the normal path of an archive mounted by a relative path (#2383).
<!-- area: Compatibility -->
