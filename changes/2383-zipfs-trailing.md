<!-- area: Compatibility -->
- **`zipfs mount` reads an archive with bytes after it:** the end record of an archive no longer has to end the file, as in Tcl, so an archive with data appended mounts.
