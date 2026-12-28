- **`ztcl run` and `ztcl test` stop at a path of the project that is no file and no folder** (#1370). A named pipe in `main`, `files`, `data`, or `tests` made the command wait with no end. It is now an error, as a device and a socket are.
<!-- area: Tools -->
