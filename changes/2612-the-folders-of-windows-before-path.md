<!-- area: Platforms -->
- **On Windows, `exec` and `auto_execok` look in the system folder and the Windows folder before `PATH`** (#2612), in the order of Tcl. `exec attrib` runs with a `PATH` that has no system folder, and a bare name such as `find` or `timeout` runs the program of Windows before one of `PATH`, as in tclsh. As before, ztcl does not look in the working folder.
