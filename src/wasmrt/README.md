# `src/wasmrt`: the WebAssembly engine

This folder runs WebAssembly modules inside ztcl. A script loads a `.wasm` file with the command `ztcl::wasm` and calls its functions. The code of the module stays in the limits of the interpreter: it uses compute units and memory of the script, and it reaches the host only through functions that the script gives it.

ztcl itself compiled to WebAssembly is another subject. Its root is `../wasm.zig`.

## How it works

The path of this script:

```tcl
package require ztcl::wasm
set m [ztcl::wasm load add.wasm]
set i [ztcl::wasm instantiate $m]
puts [ztcl::wasm call $i add 2 3]
```

1. `load` is `cmdLoad` in `cmd.zig`. `decode` in `module.zig` reads the file, checks that it is valid, and writes each function in an internal code, all in one pass.
2. `instantiate` links the imports, and `Store.instantiate` in `exec.zig` makes the memories, the tables, and the globals.
3. `call` is `cmdCall`. It converts `2` and `3` to the types of the function and calls `Store.invoke`.
4. `run` in `exec.zig` asks for machine code. The first run compiles the whole module with `jit_x64.zig` or `jit_a64.zig`. When the JIT cannot take the module, the interpreter in `exec.zig` runs the internal code.
5. The result goes back as a Tcl value. A trap, such as a division by zero, is a Tcl error.

An import can be a Tcl command. `hostCall` in `cmd.zig` runs it, and that command can call the module again.

## Where to look

| To change | Open |
|---|---|
| A subcommand of `ztcl::wasm` | `cmd.zig` |
| What the decoder accepts | `module.zig`, `types.zig`, and `constexpr.zig` |
| What an instruction does | `exec.zig` |
| SIMD, threads, GC objects, or stack switching | `simd.zig`, `atomics.zig` and `shared_mem.zig`, `gc_compile.zig` and `gc.zig`, `cont.zig` |
| The machine code | `jit_x64.zig` and `jit_a64.zig`, with `jit_x64_simd.zig` and `jit_a64_simd.zig` for SIMD |
| The registers that the JIT gives to values | `jit_cache.zig` |
| Helpers and traps of the machine code | `jit_rt.zig` |
| Components | `component.zig` for the bytes and the types, `component_cmd.zig` for the links and the calls, and `component_values.zig` for the values of a call, and `component_wit.zig` with `wit.zig` for the check against a WIT file |
| WASI preview 1 (files, clock, arguments) | `wasi.zig` |
| The features of ztcl for a module, such as `vm` or `location` | `host.tcl`, `host_vm.tcl`, `host_device.tcl` |
| C packages of Tcl in WebAssembly | `cext.zig` |

## What to watch out for

- The interpreter and the JIT must agree on results, traps, compute units, and the bytes of memory. A change of one needs the same change in the other, in both backends.
- A call and each pass of a loop use one compute unit, and so do each 64 instructions with no other unit between them. A new instruction that does work of any length must pay for it (`Store.bulk`).
- When the units are used, the interpreter and the JIT ask the store for more (`Store.more_units`), and stop only when it gives none. `interp limit` of Tcl gives the units out in parts in this way. The store lets nothing call into it while it asks (`Store.asking`), because a function stands in the middle of its code then.
- A host function can call into the store again, and the value stack can then move. Do not keep a pointer into the stack or into a linear memory across such a call.
- With guard pages (`guard.zig`), the machine code has no bounds check on a load. A signal handler turns the fault into a trap. The `ztcl` program turns this on, and a library does not unless its embedder asks.
- WASI gives a module only what the capabilities of the script permit. Files go through the folder jail of `../fsroot.zig`.
- The WebAssembly builds of ztcl do not have this folder.

## How to test it

```sh
zig build test                               # tests.zig and the *_tests.zig files
zig build wasm-fuzz -- -seed 1 -count 300    # random modules, in the JIT and in the interpreter
zig build wasm-spec -- FILE.json...          # the spec tests of WebAssembly
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/wasm/run.tcl
```

`run.tcl` builds the WASI programs of `tests/wasm/` in C and Zig, and in Go when `tinygo` is on the PATH. It runs each one and compares its output with a file. [wasm-engine.md](../../docs/dev/wasm-engine.md#spec-tests) says how to make the JSON files of the spec tests.

## More

- [modules/wasm.md](../../docs/modules/wasm.md) and [wasm-host.md](../../docs/modules/wasm-host.md): the commands.
- [wasm-engine.md](../../docs/dev/wasm-engine.md): the design of the engine and of the JIT.
- [speed-wasm-engine.md](../../docs/dev/speed-wasm-engine.md): the registers and the measures.
