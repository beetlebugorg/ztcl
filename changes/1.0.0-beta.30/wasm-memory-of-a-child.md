<!-- area: Embedding -->
- **Fix the memory count of a WebAssembly module in a child interpreter.** A memory with guard pages now counts in the interpreter that has the heap, so `--mem` and `mem_limit` hold for the modules of a child too. A build with safety checks ended when such a child went.
