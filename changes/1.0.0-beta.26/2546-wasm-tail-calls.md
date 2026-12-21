- **Tail calls in the wasm engine**: `ztcl::wasm` reads `return_call` and `return_call_indirect` of WebAssembly 3.0. A tail call takes the frame of its caller, so a chain of tail calls uses no stack, and `ztcl::wasm info` lists `tail_call` (#2546).
<!-- area: Modules -->
