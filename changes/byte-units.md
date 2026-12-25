<!-- area: Tools -->
- **`--mem 64M` works**: `--mem`, `--gpu-memory`, `--thread-mem`, and `--threads-mem` read K, M, and G as units of 1,024. So do `-max-mem` of `ztcl compile` and the limits of threads of `ztcl build`, `ztk`, and `ztcl.project`. A plain number is still a number of bytes.
