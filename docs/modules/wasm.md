# Module `ztcl::wasm`

`ztcl::wasm` runs WebAssembly modules inside ztcl. A program in C, Rust, Zig, Go (TinyGo), AssemblyScript, or another language that compiles to wasm runs in the sandbox and the limits of the interpreter. The engine is part of ztcl: a validating decoder of the binary format and an interpreter, written in Zig from the WebAssembly specification. [Design](../dev/wasm-engine.md) has the plan and its state.

The module needs no capability for a module that has only its own imports. A module reaches only its linear memory and the imports that the script gives it. `ztcl::wasm load` reads a file, so it needs the capability `file`. The WASI imports follow the capabilities of the interpreter: see [WASI](#wasi).

The engine reads core WebAssembly 2.0: multi-value, bulk memory, reference types, sign extension, and the non-trapping float to int conversions. It also reads the extended constant expressions, the exception handling of WebAssembly 3.0 (tags, `exnref`, `try_table`, `throw`, and `throw_ref`), and the tail calls of WebAssembly 3.0 (`return_call` and `return_call_indirect`): a tail call takes the frame of its caller, so a chain of tail calls uses no stack. It reads the wide arithmetic of WebAssembly 3.0 too: `i64.add128`, `i64.sub128`, `i64.mul_wide_s`, and `i64.mul_wide_u`. It reads the fixed-width SIMD of WebAssembly 2.0: the type `v128` and its instructions. It reads the relaxed SIMD of WebAssembly 3.0 too, and gives each relaxed instruction a fixed result: the result of the instruction that it relaxes, and a fused multiply-add for `relaxed_madd` and `relaxed_nmadd`. A call from Tcl does not pass a `v128`: a function that takes or gives one returns the error `ZTCL WASM VALUE`. It reads the multiple memories and the memory64 of WebAssembly 3.0: a memory index on each load, store, and memory instruction, and memories with i64 addresses of up to 2^48 pages. Each memory counts in the memory limit of the interpreter. A module with multiple memories or memory64 runs in the interpreter, not the JIT. It reads the custom page sizes of WebAssembly too: a memory with a page of 1 byte in place of 64 KiB, so a small module uses only the memory that it needs. It reads the typed function references of WebAssembly 3.0: the reference types `(ref $t)` and `(ref null $t)`, `call_ref`, `return_call_ref`, `ref.as_non_null`, `br_on_null`, `br_on_non_null`, locals with no default value, and tables with an init expression. A call from Tcl passes a typed reference as a `funcref`. It reads the GC types of WebAssembly 3.0: rec groups, sub types, struct and array types with packed i8 and i16 fields, `i31`, the abstract heap types (`any`, `eq`, `struct`, `array`, `none`, and the rest), `ref.test`, `ref.cast`, `br_on_cast`, `ref.eq`, and the conversions between `any` and `extern`. Two types are the same when their rec groups are the same, also in two modules. A constant expression can make a struct or an array, and read each earlier global. The engine frees the structs, arrays, and continuations that the module can no longer reach, with mark and sweep: a collection runs when the bytes of the new objects reach the bytes of the live ones (1 MiB at least), and before a memory limit error, so it runs at the same points in each run, and uses one compute unit for each 4,096 words that it reads. It checks the memory limit of the interpreter before it makes an object. A call from Tcl passes an i31 as a number, and a struct or an array as a word `wasmobjN.G`: the object stays while the instance of the call lives, counts in the memory limit, and the word gives an error after `ztcl::wasm delete` of that instance. It reads the threads of WebAssembly: shared memories, the atomic loads, stores, read-modify-writes, and compare-exchanges, `atomic.fence`, and `memory.atomic.wait32`, `wait64`, and `notify`. A shared memory takes the bytes of its maximum size when the module starts, and counts the bytes of its current size in the memory limit. A wait on a memory that is not shared traps, and a notify on one wakes no thread. `ztcl::wasm memory INSTANCE share` gives the handle of a shared memory, and an instance in the interpreter of another thread imports it with `-imports`, so the threads of a module run on the workers of [`thread::create`](../threads.md). The bytes count in the memory limit of each interpreter that holds the memory, so a grow fails at the lowest limit. A module with threads runs in the interpreter, not the JIT. It reads the stack switching of WebAssembly: continuation types, `cont.new`, `cont.bind`, `suspend`, `resume`, `resume_throw`, `resume_throw_ref`, and `switch`, so a language that compiles to wasm has coroutines, generators, and green threads. A continuation runs on its own value stack in the interpreter; a resume takes it, and a second resume traps. A suspend with no handler, or with its handler past a host function, traps. A store has at most 10,000 live continuations and 10,000 nested resumes, and the stacks of the continuations count in the memory limit. A module with continuations runs in the interpreter, not the JIT, and a call from Tcl passes a continuation as a word `wasmobjN.G`. It reads the tables of memory64 too: a table with i64 addresses. The engine passes the 64,966 tests of the 283 files of the spec test suite of WebAssembly 3.0 and of the files of the wide-arithmetic, custom-page-sizes, threads, and stack-switching proposals (`./dev check run wasm-spec`, 2026-12-20, Linux x86_64), with the JIT and without it. A module with tail calls, typed references, or the GC types runs in the interpreter, not the JIT. The JIT compiles SIMD with SSE4.2 on x86-64 and NEON on arm64; on an x86-64 CPU without SSE4.2, a module with SIMD runs in the interpreter.

An exception that no `try_table` catches ends the call with the error `wasm trap: uncaught exception`. A trap and an error of Tcl in a host function are not exceptions: no `catch_all` takes them. Each throw, and each frame that an exception leaves, uses one compute unit. A module with exceptions runs in the interpreter, not the JIT.

The module is in the native `ztcl` programs. It is not in `ztcl.wasm`. The build flag `-Dmod-wasmrt=false` leaves it out.

## An example

The bytes below are a module with one function `add` of two `i32` values. A module from a compiler is a file, for `ztcl::wasm load`.

<!-- run: native -->
```tcl
package require ztcl::wasm
set bytes [binary decode hex 0061736d0100000001070160027f7f017f030201000707010361646400000a09010700200020016a0b]
set m [ztcl::wasm new $bytes]
set w [ztcl::wasm instantiate $m]
puts [ztcl::wasm call $w add 40 2]
puts [ztcl::wasm exports $m]
```

```text
42
add func {{i32 i32} i32}
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::wasm)
[//]: # (end commands)

## Values

| Type | Tcl value |
|---|---|
| `i32` | An integer from -2147483648 to 4294967295. A result is signed. |
| `i64` | An integer. A result is signed. |
| `f32`, `f64` | A floating-point number. |
| `externref` | An integer, or an empty string for null. |
| `funcref` | The address of a function in the store, or an empty string for null. |

With `-raw`, `call` reads and gives each value as the unsigned integer of its bits: an `f64` is its 64 bits. Use it for the exact bits of a NaN.

## Host functions

An import of `-imports` is a Tcl command. Wasm code can call Tcl code with it, and that code can call the instance again.

<!-- run: native -->
```tcl
package require ztcl::wasm
# (import "env" "log" (func (param i32))) and an export "run" that calls it with 7.
set bytes [binary decode hex 0061736d0100000001080260017f00600000020b0103656e76036c6f670000030201010707010372756e00010a08010600410710000b]
set m [ztcl::wasm new $bytes]
proc log {x} { puts "log $x" }
set w [ztcl::wasm instantiate $m -imports {env {log log}}]
ztcl::wasm call $w run
```

```text
log 7
```

### A GUI app in another language

A host function is enough for a program in Rust, Go, or JavaScript to drive a native window of [ztk](https://beetlebug.org/ztk/). The module calls one import with a Tk command as text, and the host calls one export for each event. The repository [ztk-wasm-demos](https://github.com/beetlebugorg/ztk-wasm-demos) has a spreadsheet and a vector drawing app in each of the three languages, with one host script of 96 lines. [Apps in Rust, Go, or JavaScript](https://beetlebug.org/ztk/other-languages/) in the ztk docs tells how it works.

### Features of ztcl in another language

[`ztcl::wasm::host`](wasm-host.md) gives a module a family of typed imports for a feature of ztcl, when the host grants it and has the capability of the feature. The family `vm` lets a module in Rust or Go start Linux guests of `ztcl::vm` and run programs in them.

## Components

A component is a module with typed functions. Its types include texts, lists, and records, and a [WIT file](https://component-model.bytecodealliance.org/design/wit.html) describes them. `ztcl::wasm component` decodes the bytes of a component, and `instantiate` and `call` run it.

<!-- run: native -->
```tcl
package require ztcl::wasm
# import log: func(x: s32), and export add: func(a: s32, b: s32) -> s32, which calls log with a.
set bytes [binary decode hex 0061736d0d000100070801400101787a01000a080100036c6f67010008050101000000014f0061736d01000000010b0260017f0060027f7f017f0209010168036c6f670000030201010707010361646400010a0d010b0020001000200020016a0b0011046e616d650002016d01060100036c6f670210020101036c6f67000000000101681200070b01400201617a01627a007a060901000001010361646408060100000100010b0901000361646401010000300e636f6d706f6e656e742d6e616d65010600000100016c010600110100016d01060012010101690107010100036c6f67]
set c [ztcl::wasm component $bytes]
puts [ztcl::wasm exports $c]
set i [ztcl::wasm instantiate $c -imports {log puts}]
puts [ztcl::wasm call $i add 40 2]
```

```text
add func {{a s32 b s32} s32}
40
42
```

A component reaches only the functions that `-imports` gives it. It gets no files, no clock, and no random numbers. ztcl refuses a component that imports WASI, and the error lists the names. In Rust, build for the target `wasm32-unknown-unknown`, because `wasm32-wasip2` adds these imports.

### Values

Each type of WIT has one Tcl form, for an argument, for a result, and for the values of an import.

| Type | Tcl value | Example |
|---|---|---|
| `bool` | A boolean. A result is 1 or 0. | `1` |
| `s8` to `s64`, `u8` to `u64` | An integer in the range of the type. | `-128` |
| `f32`, `f64` | A floating-point number. | `20.5` |
| `char` | One character. | `x` |
| `string` | A string. A lone surrogate is an error. | `hello` |
| `list<u8>` | A byte string. | `\x00\xff` |
| `list<T>` | A list. | `{1 2 3}` |
| `tuple<A, B>` | A list with one item for each type. | `{1 kitchen}` |
| `record` | A dict with each field, and no other key. | `{name kitchen value 20.5}` |
| `variant` | The name of the case, or a list of the name and the value. | `{show 7}` |
| `enum` | The name of the case. | `auto` |
| `flags` | A list of the names that are set. | `{read write}` |
| `option<T>` | An empty list for `none`, or a list of one value. | `{7}` |
| `result<T, E>` | `ok` or `error`, with the value as for a variant. | `{ok 7}` |

This component adds 1 to the value of each reading of a list, and calls its import `log` with each name.

<!-- run: native -->
```tcl
package require ztcl::wasm
# record reading { name: string, value: f64 }
# import log: func(line: string), and export warmer: func(readings: list<reading>) -> list<reading>.
set bytes [binary decode hex 0061736d0d0001000710017202046e616d65730576616c7565750a0d01000772656164696e67030000070b014001046c696e657301000a080100036c6f670102015a0061736d0100000001090160047f7f7f7f017f0302010005030100010607017f0141c0000b070902016d0200017200000a17011500230041076a41787124002300230020036a24000b000f046e616d650002016d07040100016302040100000006070100020100016d08070101000001030001af010061736d01000000010c0260027f7f0060027f7f017f020e0200016d02000100036c6f67000003020101070501017700010a5a015801027f200021022000200141106c6a21030240034020022003460d01200228020020022802041000200220022b030844000000000000f03fa0390308200241106a21020c000b0b41082000360200410c200136020041080b0020046e616d650002016e01040100016c020f01010400017001016e02017103016506070100020100016d0213020102016d0201036c6f6700000001010012010713037001700140010872656164696e677303000406130300000102017700020100016d000001000172080a010000010203020402050b0c0100067761726d657201010000410e636f6d706f6e656e742d6e616d65010600000100016c010900110200016d01016e01090012020001610201620107010100036c6f670109030200027227010172]
set w [ztcl::wasm instantiate [ztcl::wasm component $bytes] -imports {log puts}]
puts [ztcl::wasm call $w warmer {{name kitchen value 20.5} {name porch value -3}}]
```

```text
kitchen
porch
{name kitchen value 21.5} {name porch value -2.0}
```

The values of one call have a limit of 1,048,576 bytes in the memory of the component, for the arguments and the results together, and `-most` of `instantiate` or `call` changes it. A call with more bytes is an error with the code `ZTCL WASM MOST`. Each item of a list uses one compute unit.

ztcl does not read resources, streams, async functions, and components inside a component. A component with one of them is an error with the code `ZTCL WASM COMPONENT UNSUPPORTED`.

### A WIT file for plugins

A program that loads components of other people can keep its own WIT file. `-wit` gives the text of the file, and `-world` gives the name of a world in it. ztcl then refuses a component that imports a function outside the world, that has another type, or that has no function for an export of the world. The error comes before any code of the component runs.

```tcl
set c [ztcl::wasm component $bytes -wit $wit -world plugin]
```

```text
the component imports what the world "plugin" does not have: "open"
```

A component can leave out an import of the world, and it can have more exports. Without `-wit`, a component has the types that it brings.

[`examples/wasm/component`](../../examples/wasm/component) has a WIT file, a host in Tcl, and the same plugin in Rust and in Zig. The top of each source has the commands that build it. The host calls the plugin with a list of records:

```sh
ztcl --allow file,channels --tclsh host.tcl rust.wasm
```

```text
2 readings
ok {show {{name {now kitchen} value 21.5} {name {now porch} value -2.0}}}
0 readings
ok nothing
error {no news}
```

### Errors

An error in a call can stop the code in the middle of its work. The instance is then broken, and each later call of it is an error with the code `ZTCL WASM BROKEN`. Make a new instance of the component to go on.

## The JIT

On x86-64 Linux and Windows, and on arm64 macOS and Linux, the engine compiles a module to machine code at its first call, and the calls run in that code. Elsewhere the interpreter runs. iOS forbids code made at run time, so a guest on iOS always runs in the interpreter; a native form of a module made at build time is the later answer there. The JIT gives the same results, traps, compute units, and NaN bits as the interpreter: the CI runs the spec tests in both, and a fuzzer compares the two on random modules. `ztcl::wasm jit 0` turns the JIT off for the interpreter, and `ztcl::wasm jit` gives 1 when it is on.

## Limits

- **Compute.** Each call and each pass of a loop uses one compute unit of the interpreter, and each 64 instructions with no such unit between them use one more, so a loop with a long body costs what its body costs. A copy or a fill of memory or a table uses one unit for each 4,096 bytes or elements. A runaway loop of C code stops at the compute limit, as a Tcl loop does. `call -limit units` caps one call: the call then stops with the error `wasm trap: compute limit reached` (`ZTCL WASM LIMIT`), which `catch` can catch, and the units that the call used leave the limit of the interpreter.
- **Memory.** The bytes of the modules, the linear memories, the tables, and the stack of the engine count toward the memory limit of the interpreter. `memory.grow` gives -1 at the memory limit.
- **Stack.** The engine keeps its frames in its own memory, up to 20,000 frames and 1,048,576 values. A deeper recursion traps with `call stack exhausted`, and the host keeps running.

A trap gives the error `wasm trap: TEXT` with the error code `ZTCL WASM TRAP TEXT`. The texts are the texts of the spec tests, such as `integer divide by zero` and `out of bounds memory access`.

## C packages

A Tcl package in C builds for WebAssembly with the stub library of ztcl, as in [C packages](../dev/cext.md): `zig cc -target wasm32-wasi -mexec-model=reactor -DUSE_TCL_STUBS pkg.c libztclstubs.a` with the exports `ztcl_cext_*` and the init function. `ztcl::wasm package` loads it in the native ztcl: the commands of the package are commands of the interpreter, and the package runs in the limits of the interpreter. The package gets the imports of WASI with no folder, unless `-wasi` gives one. The package of SQLite (`tclsqlite3.c`) loads this way.

```tcl
package require ztcl::wasm
ztcl::wasm package sqlite.wasm Sqlite3
sqlite3 db :memory:
db eval {create table t(a)}
```

## WASI

`ztcl::wasm run` and `instantiate -wasi` give a module the imports of WASI preview 1, so a plain `wasm32-wasi` program of C (`zig cc -target wasm32-wasi`), Zig, Rust, or TinyGo (`-target=wasip1`) runs. Each import goes through the capabilities of the interpreter:

| WASI | ztcl |
|---|---|
| Arguments and environment | Only the values of `args` and `env`. The first argument of `run` is the name of the module. |
| Standard output and error | `puts -nonewline stdout` and `stderr`, so the output goes to the channel or to the callback of the embedder. |
| Standard input | The text of `stdin`, then the end of the file. |
| Files | Each pair of `dirs` is a preopened folder: the guest name and a path of ztcl. It needs the capability `file`. The folder is inside the root folder of the jail, or a host path in host mode. A guest path stays inside its folder: `..` above the folder gives `ENOTCAPABLE`. |
| Clocks | `clock_time_get` needs the capability `clock`. Without it, the call gives `ENOTCAPABLE`. |
| Random bytes | `random_get` needs the capability `random`. |
| `poll_oneoff` | A clock subscription is due at once: the engine does not sleep. |
| Sockets, links, and symlinks | `ENOTSUP`. |

Each call of a WASI function uses one compute unit.

```tcl
package require ztcl::wasm
# A C program, built with: zig cc -target wasm32-wasi -O2 hello.c -o hello.wasm
set code [ztcl::wasm run hello.wasm -args {a b} -env {WHO me} -dirs {. .}]
```
