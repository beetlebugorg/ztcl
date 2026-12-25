<!-- area: WebAssembly -->
- **A program that runs no WebAssembly has no region for JIT code of the wasm engine.** Each `ztcl` program reserved 1 GiB for it at its start, and on an arm64 Mac that region is `MAP_JIT`. The guard pages of `ztcl::wasm`, with the region and the handler for faults, now come with the first module.
