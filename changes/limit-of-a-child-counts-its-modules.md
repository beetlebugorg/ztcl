<!-- area: Embedding -->
- **Count the modules of a child in its memory limit.** `interp limit child memory` now counts what `ztcl::wasm` holds for the child and for the children below it: memories, shared memories, tables, exceptions, objects, stacks, and code. Before, only the heap of the child counted, so a module could take all the memory of the program.
