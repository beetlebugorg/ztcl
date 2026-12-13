- **A build of a Rust extension runs cargo on macOS** (#2379): `ztcl build`, and a project that ztk runs, stopped with "programmer bug caused syscall error: BADF" in a project of the current folder. The cargo process now inherits the current folder.
<!-- area: Tools -->
