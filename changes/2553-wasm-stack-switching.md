- **Stack switching in the wasm engine**: `ztcl::wasm` reads the continuations of WebAssembly, with `cont.new`, `cont.bind`, `suspend`, `resume`, `resume_throw`, `resume_throw_ref`, and `switch`, and `ztcl::wasm info` lists `stack_switching` (#2553).
<!-- area: Modules -->
