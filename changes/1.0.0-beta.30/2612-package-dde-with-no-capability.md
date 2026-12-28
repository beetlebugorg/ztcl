<!-- area: Platforms -->
- **On Windows, `package require dde` with no capability `dde` gives "can't find package dde"** (#2612). It gave "attempt to provide package dde 1.5.0 failed: bad return code: 2", and the error code is `TCL PACKAGE UNFOUND` now.
