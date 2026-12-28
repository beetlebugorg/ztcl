<!-- area: Fixes -->
- **Name four more system errors in `-errorcode`** (#2672): a `file sync` on a drive that has no sync gives `ENOTSUP` or `ENOTTY`, as Tcl names them, and `ESTALE` has its name too. They were `EIO`, the error of a drive that fails.
