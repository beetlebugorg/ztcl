# Components in `ztcl::wasm`

A component is a set of WebAssembly modules with typed functions. A program in Rust, Zig, or Go gets its interface from a WIT file, and ztcl calls its functions with Tcl values. This page has the plan and the design for [#202](https://github.com/beetlebugorg/ztcl/issues/202).

## Steps

| Step | State |
|---|---|
| Decode a component, link its imports to Tcl commands, and call functions of numbers. | Done. |
| Pass texts, lists, records, variants, options, results, enums, and flags. | Done. |
| Check a component against a WIT file with `-wit` and `-world`. Add an example in Rust and in Zig. | Next. |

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
5. A wrong result of a Tcl command of an import is an error of the call, and the instance is broken.
6. The compute limit and the memory limit of the interpreter apply to the code, as for a module. `-limit` gives a call its own limit.

## Values of a call

`src/wasmrt/component_values.zig` copies the values between Tcl and the memory of the component. The [canonical ABI](https://github.com/WebAssembly/component-model/blob/main/design/mvp/CanonicalABI.md) gives the bytes. No address and no handle goes to Tcl, and no value of Tcl keeps a pointer into the memory.

**From Tcl to the component.** The work has two steps.

1. ztcl checks each value and writes its bytes to a buffer of the host, one block for each list and each text. A wrong value ends the call here, before the code runs.
2. ztcl calls the function `realloc` of the component for each block, checks the address that it gives, and copies the block. The address must have the alignment of the type, and the whole block must be in the memory. A call of an import from `realloc` is a trap.

The calls of `realloc` have the order and the sizes of the specification. One thing differs: ztcl copies the blocks after the last call of `realloc`, and the specification writes some bytes between the calls. A `realloc` that reads the blocks that it gave before can see this. No tool makes such a function.

**From the component to Tcl.** ztcl checks each address with its length, without overflow, and each alignment, case number, character, and text in UTF-8. A wrong one is a trap.

**The limit.** Each byte that ztcl reads or writes counts toward `-most`, and it counts before ztcl makes a value of it. Two items of a list can have the address of the same text. The bytes of that text count two times, so a small memory cannot make a large value. Each item of a list also uses one compute unit, because a Tcl value needs more work and memory than its few bytes in the component.

**Speed.** The decoder computes the offsets, the sizes, and the flat types of each function one time. It also keeps one Tcl value for each name of a field and a case, and all dicts of the calls use it. A `list<u8>` is one copy.

Measured with the release build on x86-64 Linux: a call with a text and a list of one record, and a result of the same size, needs 0.9 µs. A list of 1,000 records with a text and two numbers, in and out, needs 530 µs. A byte array of 500,000 bytes, in and out, needs 55 µs.

`src/wasmrt/component_values_tests.zig` has a component whose functions give the address and the length of their choice, and a `realloc` that gives a wrong address, calls an import, or traps.

## Checks of the decoder

The bytes can come from a stranger. The decoder checks each index, each length, and the nesting of the types. It limits the count of the types, so that a small file cannot ask for much memory. It compares the core type of each function with the type that the canonical ABI gives, and the core type of each import of a module with the function that it gets.

The tests in `src/wasmrt/component_tests.zig` cut each component at each byte, and change each byte to 10 other values. They also fail each allocation of the decoder one time.
