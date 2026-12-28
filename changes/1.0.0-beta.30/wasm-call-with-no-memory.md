<!-- area: Fixes -->
- **A WebAssembly module with no memory runs again in the `ztcl` program**: its first call waited for itself and never ended, when no module with a memory was there before it.
