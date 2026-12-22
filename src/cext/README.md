# `src/cext`: C packages and the C API of Tcl

This folder lets C code that was written for Tcl run on ztcl. It has the functions of the C API of Tcl, such as `Tcl_CreateObjCommand` and `Tcl_NewStringObj`, written in Zig. The same functions serve three uses:

- **`load`**: a script loads a C package, such as an extension for tclsh. The build needs `-Dcext=true`, and the script needs the capability `cext`.
- **libztcl**: a shared library that a program links in place of the libtcl of Tcl.
- **WebAssembly**: a C package that is compiled to WebAssembly.

A C package finds the functions through a stubs table: a list of function pointers in a fixed order. Each place in the list is a slot.

## How it works

The path of `load ./hello.so`, a package with one command `hello`, and then a call of `hello`:

1. `cmdLoad` in `cext.zig` opens the file with `dl.zig`, looks up `Hello_Init`, and calls it with a `Shadow`. The start of the `Shadow` has the memory layout of a `Tcl_Interp`, and the rest belongs to ztcl.
2. The package calls `Tcl_InitStubs`, which reads the stubs table from the `Shadow`. `stubs.zig` built the table at compile time: it looks for each slot name in the files of its list `groups`.
3. The package calls `Tcl_CreateObjCommand` (`host.zig`). It goes through `native.zig` and `zside.zig`, and adds a normal command to the interpreter.
4. The script calls `hello`. `cmdC` in `native.zig` converts the words, and `ztcl_cext_dispatch` in `host.zig` calls the C function with `Tcl_Obj` records (`obj.zig`).
5. The C function sets a result. `native.zig` converts it to a `Value` of ztcl.

In WebAssembly, `wasm_stubs.zig` builds the table from the shared files, and the calls to ztcl are imports of the module.

## Where to look

| To change | Open |
|---|---|
| A function of the C API | The file of its subject: `strings.zig`, `lists.zig`, `vars.zig`, `namespaces.zig`, `hash.zig`, `chan.zig`, and so on |
| A function that a typed Zig function can do | Add an entry to `model.zig`. `wrap.zig` makes the C function from it. |
| `Tcl_Obj`, reference counts, and results | `obj.zig` |
| How a list or a byte array goes to C with no copy | `vobj.zig` |
| `load` | `cext.zig` and `dl.zig` |
| How a slot reaches the interpreter | `host.zig` (the C side), `native.zig`, and `zside.zig` (the ztcl side) |
| What a program that links libztcl needs | `app.zig`, `notify.zig`, and `../libztcl.zig` |
| Differences between Tcl 8.6, 9.0, and 9.1 | `api.zig` and `abi.zig` |

## What to watch out for

- C code is outside the sandbox. It has the rights of the process, and no limit of ztcl stops it.
- C code reads the fields of `Tcl_Obj`, `Tcl_Interp`, and `Tcl_HashTable` directly. Their layout must be the layout of Tcl.
- The option `-Dtcl-api` selects 8.6, 9.0, or 9.1. Tcl 9 changed the type of lengths from `int` to `Tcl_Size`. Use the types of `abi.zig`.
- A slot with no function still has a place. A call of it gives 0, writes a line to stderr, and ends as a Tcl error that names the slot. The code is `missing` in `cext.zig`.
- Many files serve the native build and the WebAssembly build. A change in one of them needs a test in both.
- `slots.zig`, `slots_9_0.zig`, and `slots_9_1.zig` come from `tools/cext/stubs.tcl`. Do not edit them.
- Zig has no C functions with `...` on some targets. `va.zig` has them.

## How to test it

```sh
zig build test-cext                      # the tests of the stubs table
zig build test-cext-native -Dcext=true   # the tests of load
./dev check run cext                     # the packages of tests/cext/, in tclsh 8.6 and in ztcl
```

The check `cext` builds a `ztcl` program with `-Dcext=true -Dtcl-api=8.6` and runs `tools/cext/check.tcl`. That tool builds each package of `tests/cext/`, runs its script in tclsh and in ztcl, and compares the outputs. It needs `tclsh8.6` and its C headers. [tools/libztcl](../../tools/libztcl/README.md) has the checks of libztcl.

## More

- [dev/cext.md](../../docs/dev/cext.md): the two paths, and the slots that ztcl has.
- [libztcl.md](../../docs/libztcl.md) and [dev/libztcl.md](../../docs/dev/libztcl.md): the shared library.
- [capi/](../../docs/capi/README.md): the reference of the C functions.
- [tools/cext](../../tools/cext/README.md): the tools.
