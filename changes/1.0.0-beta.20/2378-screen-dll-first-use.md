- **A Windows program of ztcl loads user32.dll, gdi32.dll, and shcore.dll only for `ztcl::screen`** (#2378): `ztcl::screen` loads these DLLs from the folder of the system at its first call. Before, they loaded at the start of each program.
<!-- area: Platforms -->
