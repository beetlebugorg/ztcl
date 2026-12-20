- **Threads in the wasm engine**: `ztcl::wasm` reads shared memories and the atomic instructions of WebAssembly, with `memory.atomic.wait32`, `wait64`, and `notify`. `ztcl::wasm memory INSTANCE share` gives the handle of a shared memory, which an instance in another thread imports with `-imports`, and `ztcl::wasm info` lists `threads` (#2550).
<!-- area: Modules -->
