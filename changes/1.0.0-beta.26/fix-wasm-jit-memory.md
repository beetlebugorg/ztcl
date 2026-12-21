<!-- area: Wasm -->
- `ztcl::wasm`: when the JIT has no memory for the code of a module, as
  on macOS with many modules alive, the interpreter runs the module with
  the same results, in place of the error "the script used too much
  memory".
