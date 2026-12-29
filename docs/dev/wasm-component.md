# Components in `ztcl::wasm`

A component is a set of WebAssembly modules with typed functions. A program in Rust, Zig, or Go gets its interface from a WIT file, and ztcl calls its functions with Tcl values. This page has the plan and the design for [#202](https://github.com/beetlebugorg/ztcl/issues/202).

## Steps

| Step | State |
|---|---|
| Decode a component, link its imports to Tcl commands, and call functions of numbers. | Done. |
| Pass texts, lists, records, variants, options, results, enums, and flags. | Next. |
| Check a component against a WIT file with `-wit` and `-world`. Add an example in Rust and in Zig. | Later. |

## What ztcl reads

A component of `wasm-tools component new` has core modules, instances of them, imports, and exports. The decoder reads these parts and the types of the values.

It stops with `ZTCL WASM COMPONENT UNSUPPORTED` for each other part: resources, streams, futures, async functions, a component inside a component, an instance of a component, a value section, a start section, a memory of 64 bits, and a text encoding other than UTF-8. It also stops when a lifted function is a lowered import, because no tool makes that form.

## Imports

- An import is a function, or an interface with functions. `-imports` gives a Tcl command for each function.
- A component has no import from ztcl itself. The error for a missing import names each one, and it comes before code of the component runs.
- A component that imports an interface whose name starts with `wasi:` stops in the decoder. The error lists the interfaces. Rust adds them for the target `wasm32-wasip2`, and it adds none for `wasm32-unknown-unknown`.

## Rules of a call

1. The arguments become numbers before the code runs. A wrong value is an error, and the instance stays good.
2. While a call runs, the instance takes no other call, and `delete` of it is an error. The code `ZTCL WASM BUSY` marks both.
3. While the post-return function runs, a call of an import is a trap.
4. After an error in the code or in a Tcl command of an import, the instance is broken. Its memory can be in the middle of a change, so ztcl runs no more code of it.
5. The compute limit and the memory limit of the interpreter apply to the code, as for a module. `-limit` gives a call its own limit.

## Checks of the decoder

The bytes can come from a stranger. The decoder checks each index, each length, and the nesting of the types. It limits the count of the types, so that a small file cannot ask for much memory. It compares the core type of each function with the type that the canonical ABI gives, and the core type of each import of a module with the function that it gets.

The tests in `src/wasmrt/component_tests.zig` cut each component at each byte, and change each byte to 10 other values. They also fail each allocation of the decoder one time.
