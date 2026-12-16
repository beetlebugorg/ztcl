<!-- area: Compatibility -->
- **`zipfs mkzip` of the folder `.`:** the names in the archive have no `./` at their start, as in Tcl, so `zipfs mount` and `zipfs mountdata` read the archive (zipfs-2.2, zipfs-2.8). The suite runner copies the encoding files of Tcl for a test file that reads their folder.
