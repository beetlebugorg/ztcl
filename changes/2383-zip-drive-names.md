- **Names of a zip archive with a drive or a slash at the start:** `C:/src/a.txt` and `/src/a.txt` in an archive are `src/a.txt`, as in Tcl 9.1. Before, a mount of such an archive kept `C:` in the path or failed (#2383).
<!-- area: Compatibility -->
