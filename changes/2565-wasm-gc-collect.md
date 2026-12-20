- **Collection of wasm GC objects**: the wasm engine frees the structs, arrays, and continuations that a module can no longer reach, so a loop that makes objects runs in a small memory limit. A call from Tcl passes an object as a word `wasmobjN.G`, which gives an error after its instance is deleted (#2565).
<!-- area: Modules -->
