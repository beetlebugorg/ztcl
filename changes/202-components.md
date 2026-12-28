<!-- area: ztcl::wasm -->
- **Components of WebAssembly** (#202). `ztcl::wasm component` decodes a component, and `instantiate`, `call`, `imports`, `exports`, `info`, and `delete` take its handle. A component imports Tcl commands with `-imports`, and it gets no other function. The values of a call are numbers, `bool`, and `char` at this time.
