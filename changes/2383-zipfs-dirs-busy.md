<!-- area: Compatibility -->
- **zipfs:** `zipfs mkzip` writes an entry for the folder and each folder below it, and `zipfs unmount` fails with `filesystem is busy` while a channel reads a file of the mount, as in Tcl.
