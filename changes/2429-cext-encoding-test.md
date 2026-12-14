- **The unit test of `Tcl_WinTCharToUtf` expects the form of the API level of the build** (#2429): at Tcl 9.1, a character above U+FFFF comes back as one character, so `zig build test -Dcext=true` passes again.
<!-- area: Compatibility -->
