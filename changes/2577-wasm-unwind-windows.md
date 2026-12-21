<!-- area: JIT -->
- **A stack walk through WebAssembly code on Windows** (#2577): the code of a wasm module has its own unwind info, so a debugger or a Debug build that walks the stack there no longer faults.
