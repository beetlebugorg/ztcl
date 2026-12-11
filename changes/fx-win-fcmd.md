- **Fixed:** on Windows, as in tclsh: a device name (`com1`, `NUL:`) is an absolute path, and `file normalize` gives it in capitals; `file normalize` keeps a `//?/` or `//./` prefix; `///a` is `/a`; `file attributes` reads the root folder itself; `-longname` gives `/` separators; and `glob -nocomplain` on a folder outside the root gives no match.
<!-- area: Compatibility -->
