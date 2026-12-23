<!-- area: Fixes -->
- **A module of `ztcl::wasm` that finds no memory for an instance leaves nothing behind** (#2613). A failed `instantiate` could free a list with a wrong length, or free the record of a host function that the store still used, and stop the program.
