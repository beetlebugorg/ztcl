<!-- area: Fixes -->
- **Fix an endless recursion of a proc that `ztcl compile --wasm` compiled, which could end with a `RangeError` of JavaScript.** A compiled trace that sets a trace now gives the error `too many nested evaluations`, as in the interpreter. For this a compiled proc runs about 620 levels deep in a browser.
