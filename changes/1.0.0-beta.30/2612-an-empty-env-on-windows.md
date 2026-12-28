<!-- area: Platforms -->
- **`env` on Windows keeps no empty name and no empty value** (#2612). `set env(X) {}` removes `X`, as in Tcl, `set env() a` leaves `env` as it was, and `env(path)` reads `PATH`, as the names of Windows have no case. A read of a missing element gives the message of Tcl.
