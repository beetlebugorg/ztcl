<!-- area: Platforms -->
- **Windows:** `zipfs mount` and `zipfs mountdata` refuse a mount point
  with a drive letter, `file stat` gives no `blksize` and no `blocks`,
  and a time set on a missing file of a mount says no such file, as in
  Tcl on Windows (#2502).
