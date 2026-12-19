- **`ztcl::crypto random COUNT` gives bytes of entropy.** It needs the `random` capability. The bytes come from a hook of the embedder (`Interp.hosts.random`); the `ztcl` program and the C API give the entropy of the system, and with no hook the command is an error, never a pseudo-random generator. A tape records the bytes (#2536).
<!-- area: Modules -->
