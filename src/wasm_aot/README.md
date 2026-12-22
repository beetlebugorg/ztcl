# Tcl procs to WebAssembly

This folder is the compiler behind `ztcl compile --wasm`. It turns each proc of a script into a WebAssembly function and adds the functions to a copy of the ztcl runtime. The result is one `.wasm` file that a page loads as it loads `ztcl.wasm`, but the loops in the procs run faster.

## How it works

The work has two halves: one on your machine, and one in the browser.

On your machine, `ztcl compile --wasm app.tcl -o app.wasm`:

1. `src/cli/compile.zig` reads the script and calls `scan` in `aot.zig`, which finds each `proc` and method with a literal body.
2. `compile` defines each one in a scratch interpreter to get its bytecode, and runs the verifier of the JIT on it.
3. `gen.zig` writes one WebAssembly function for the bytecode. A simple instruction becomes inline code. Each other one calls a helper of `src/jit/helpers.zig`.
4. `src/wasm_link.zig` adds the functions to the runtime, with a directory: a table from a hash of the bytecode to a function.

In the browser, when the script calls a proc:

1. The interpreter compiles the proc to bytecode as usual.
2. `prepare` in `rt.zig` looks for the hash of that bytecode in the directory, then compares all the bytes.
3. On a match, `enter` calls the function. With no match, the interpreter runs the proc.

## Where to look

| To change | Open |
|---|---|
| Which procs the compiler finds | `aot.zig`: `scan` |
| The code for an instruction | `gen.zig`: `function` |
| The layout of the directory | `aot.zig` to write, `rt.zig` to read |
| The options of the command | `../cli/compile.zig` |

## What to watch out for

- A compiled proc must behave as the interpreter does: the same output, errors, compute units, and memory count.
- The compiler and the runtime must come from the same version of ztcl. A changed bytecode gives another hash. Then the proc runs in the interpreter, with no error message.
- A change of the directory needs a new `version` in `rt.zig`, and a change of both sides.
- The scan sees only literal text. A proc that a script builds at run time still works, at the speed of the interpreter.
- `rt.zig` is active only in a WebAssembly build with the option `aot` (`rt.built`). In each other build, its calls compile to no code.

## How to test it

```sh
zig build install wasm wasm-aot
node tests/web/wasm-aot.mjs --quiet --sweep 4 tests/jit/*.tcl tests/mem/*.tcl
./dev check run wasm-aot
```

The Node.js test runs each script compiled and interpreted, and compares the two. The check adds the Tcl suite and a fuzzer.

## Read more

- [The design](../../docs/dev/wasm-aot.md)
- [WebAssembly for users](../../docs/webassembly.md)
