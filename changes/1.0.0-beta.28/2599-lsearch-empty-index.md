<!-- area: Core -->
- **`lsearch` with an empty list for `-index`** (#2599): `lsearch -stride 2 -index {} {a b} a` stopped the program. An empty list is now the same as no `-index`, as in Tcl, so `-subindices` with it is an error.
