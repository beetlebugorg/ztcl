<!-- area: Compatibility -->
- **Small faults of `string`** (#2599): `string toupper abc -1` changes the first character, also for `tolower` and `totitle`. `string is -failindex` gives the right index for a dict with a character above U+007F, and for the numbers of Tcl 9.1 such as `1_000x`. `string first`, `string last`, and `string range` give the error of a bad index.
