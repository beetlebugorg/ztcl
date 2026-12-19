- **`web::` for embedders**: `ztcl.zig` exports `wasmweb`, so a WebAssembly module that links ztcl, such as `ztk.wasm`, can register the commands `web::` and load the Tcl wrappers of their groups with `loadLib`.
<!-- area: WebAssembly -->
