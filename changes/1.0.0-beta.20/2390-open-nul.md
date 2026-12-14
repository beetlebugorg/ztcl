- **`open NUL` on Windows (#2390):** in host mode, `open NUL` opens the null device of Windows for reading and writing, as in tclsh on Windows. The names `nul`, `//./NUL` and `\\.\NUL` open it too. Before, each gave "permission denied". A root has no devices, so `open NUL` there still gives "permission denied".
<!-- area: Platforms -->
