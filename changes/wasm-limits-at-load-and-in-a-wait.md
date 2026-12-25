<!-- area: Embedding -->
- **The limits of a WebAssembly module count from the start.** The memory limit counts the tables of a new instance, the decode of a module needs less memory and time, a new object of the garbage collector uses compute units for its bytes, and `Store.more_units` ends `memory.atomic.wait32` and `wait64` too. The functions of a module can have 10,000,000 locals together.
