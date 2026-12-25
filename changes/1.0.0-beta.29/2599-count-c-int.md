<!-- area: Compatibility -->
- **A count of Tcl 8.6 is a C int** (#2599): in Tcl 8.6, `string repeat`, `lrepeat`, `time`, `lsort -stride`, `fconfigure -buffersize`, and the limits of `interp limit` give `integer value too large to represent` for a value above 4294967295, and a value from 2147483648 to 4294967295 is negative. Tcl 9.1 still takes 64 bits.
