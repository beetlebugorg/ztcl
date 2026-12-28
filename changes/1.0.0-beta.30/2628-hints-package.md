<!-- area: Tools -->
- **Show the missing capability in two more places of the `ztcl` program** (#2628): when a script reads `auto_path` with `package` off, and when `package require` finds a `pkgIndex.tcl` file that it cannot run with `channels` off. The second hint takes the place of one error line for each file.
