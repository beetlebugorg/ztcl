<!-- area: Compatibility -->
- **`format` gives the values and the errors of Tcl** (#2599): `%e` and `%g` round by the exact value of the double, so `format %.2e 1.125` is `1.12e+00`.
