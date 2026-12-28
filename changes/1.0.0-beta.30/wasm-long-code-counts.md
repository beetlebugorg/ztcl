<!-- area: Embedding -->
- **A long loop of WebAssembly costs what it does.** Each 64 instructions with no other compute unit between them use one unit, so `call -limit` ends a loop with a long body as soon as one with a short body. A short loop has one unit for each pass, as before. `memory.copy` copies in one block and not byte by byte.
