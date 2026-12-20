# Compile time

The compile-time goal is 100 ms from the bytes of a whole app to code that is ready to run. The goal is for both runtimes: the JIT of Tcl (`src/jit/`) and the JIT of the wasm engine (`src/wasmrt/`). Each step below removes compile time. No step slows the code that runs to save compile time.

## The tool

`tools/bench/compile-bench.zig` measures the full compile of an app (`zig build compile-bench -- FILE... [-- FILE...]`, ReleaseFast). It runs each app 11 times in a new interpreter and prints the median of each phase.

- A Tcl app is a set of files. `parse` parses each file and the bodies of `namespace eval`, `oo::class create`, `oo::define`, the `snit` types, and `if`. `body` parses the body of each `proc`, `method`, `constructor`, and `destructor`. `bytecode` compiles each body (`vm.compileProc`). `tier1` makes the machine code of each body into an executable region (`jit/tier1.zig`), as the JIT does at the first call.
- A wasm app is one module. `parse` is the decode and the validation (`wasmrt/module.zig`). `tier1` is the machine code of all its functions (`wasmrt/jit.zig`).
- `asm` is tier 1 with no region (`tier1.assembleOnly`): the difference from `tier1` is the cost of the pages and the system calls. `code` is the bytes of machine code. `Minstr` is the user instructions of the phases, in millions (`perf_event_open`).

The host of these numbers is an Intel Core i7-6700K (4 cores, 8 threads) with a load average of 12 to 25 from other builds. The times change by up to two times from run to run, so each comparison in this page uses the instruction counts, and the times are the median of 11 runs.

## The apps

| App | Files | Bytes | Procs or functions |
|---|---|---|---|
| cards | the Tcl library of ztk and the cards app | 490,379 | 869 |
| tk91 | the Tcl library of Tk 9.1 | 1,239,242 | 695 |
| tcl91 | the Tcl library of Tcl 9.1 | 619,769 | 405 |
| sqlite-shell.wasm | the SQLite shell, `zig cc -target wasm32-wasi -O2 -s` | 1,463,581 | 2,002 |
| ztcl.wasm | the ztcl library for the web | 1,792,488 | 1,932 |

## The floor

Before this work (`origin/main` at 4c280187e):

| App | parse | body | bytecode | tier1 | total ms | Minstr | code |
|---|---|---|---|---|---|---|---|
| cards | 1.8 | 4.4 | 15.9 | 44.8 | 72 | 250 | 4.9 MB |
| tk91 | 6.3 | 4.3 | 18.6 | 43.5 | 76 | 222 | 5.2 MB |
| tcl91 | 3.4 | 2.7 | 12.4 | 31.5 | 51 | 183 | 3.4 MB |
| sqlite-shell.wasm | 47.8 | | | 113.9 | 160 | 403 | 10.0 MB |
| ztcl.wasm | 41.1 | | | 85.1 | 121 | 407 | 10.5 MB |

A Tcl app is ready to run after `parse`: 2 to 8 ms. The JIT compiles a proc at its second call, or at its first call when it has a loop, so the other phases are spread over the run. The total is the cost of a compile of each proc of the app at one time. A wasm module compiles all its functions at the first call, so its total is the time to the first call.

## Where the time goes

Tcl (cards, `perf record -e cycles:u`, the share of the whole compile):

- Tier 1 is 56 %: the templates (`tier1_x64.assemble`, 44 %), the verifier (9 %), and the copy to the region. The code is 4.9 MB for 490 KB of Tcl: about 5.6 KB of machine code for each proc. The cold paths (`emitColds`, 8.5 %) and the exit stubs (`emitStubs`, 6.2 %) are a large part. The kernel adds about 20 ms for each run: two `mprotect` calls and new pages for each function.
- The bytecode is 23 %. Most of it is the parse of the bodies of `if`, `foreach`, and the other inline scripts (`interp.scripts.compile`, 19 %).
- The encoder (`x64.Asm.op` and the functions under it) is 16 % of the whole compile.

Wasm (sqlite-shell):

- The encoder (`x64.Asm.op`) is 27 %, the code of `wasmrt.jit_x64.compile` 17 %, and `memcpy` 12 %: the buffer of the assembler grows by doubling, and the region gets a copy of the 10 MB of code.
- The decode (`module.compileBody`) is 11 %.
- The kernel adds about 38 ms for each compile: 23,000 page faults for the buffers, the internal code, and the region.

## The steps

| Step | Change |
|---|---|
| 1 | The encoder of x86-64 (`src/jit/x64.zig`) inlines `reserve`, `op`, `rex`, `modrm`, and the byte writes. The slow path of `reserve` is one function that doubles the buffer. The bytes of the code do not change (`aot-check`, the golden tests of the encoder). |
| 2 | `Asm.initFixed`, `Asm.rawN`, and `Region.beginWrite` / `endWrite`: an assembler writes into the writable pages of the region, with no buffer and no copy. The pages stay writable or executable, never both. Only the Linux form of the region has it; the other forms give null, and the caller uses a buffer and `append`. The JIT of the wasm engine uses it in a later change. |

The user instructions of the phases (the median of 11 runs; the code bytes do not change):

| App | Before | After step 1 | Change |
|---|---|---|---|
| cards | 250.2 M | 188.6 M | -25 % |
| tk91 | 222.1 M | 170.8 M | -23 % |
| tcl91 | 183.3 M | 140.5 M | -23 % |
| sqlite-shell.wasm | 402.5 M | 267.8 M | -33 % |
| ztcl.wasm | 407.2 M | 271.4 M | -33 % |

In one run of both builds one after the other, the totals went from 72 to 58 ms (cards), 76 to 57 ms (tk91), 51 to 43 ms (tcl91), 160 to 130 ms (sqlite-shell.wasm), and 121 to 131 ms (ztcl.wasm). The load of the host gives a spread of up to two times in these times.

A decode of the bodies of a code section on 8 threads gave no gain in a test (37 to 44 ms on one CPU, 43 to 46 ms on 8 CPUs, sqlite-shell.wasm): about half of the decode is allocation and page faults. The change is not in the tree.

## The gap

The Tcl apps compile all their procs in 43 to 58 ms, and a Tcl app is ready to run in its parse time (2 to 8 ms). The wasm apps are above the goal at about 130 ms. The next steps, in order of the compile time that they remove:

1. The wasm JIT compiles the functions on more than one thread, or each function at its first call. The wasm engine owns this work (`docs/dev/speed-wasm-engine.md`).
2. The wasm JIT writes in place with step 2, which removes the copy of 10 MB and about half of the page faults.
3. Smaller tier 1 code for Tcl: shared cold paths and exit stubs. The compile time follows the size of the code: 5.6 KB of machine code for each proc of the cards app.
4. A cache of the tier 1 code on disk, keyed by the hash of the bytecode (`aot.codeHash`), the layout record, and the build. The AOT table of `ztcl build --aot` already has this form. It must be off by default, and only an embedder or a flag of the `ztcl` program turns it on, because it reads and writes host files.

## The compile-time regression check

`./dev check run compile-time` (area jit, `tools/dev/checks/jit.tcl`) builds the tool and compiles the Tcl files of `tools/`, and `zig-out/lib/ztcl.wasm` when a check of the run built it. It fails when an app uses more than 10 % more user instructions for each KB of input than its line in `tools/bench/compile-base.tsv`. Instructions do not change with the load of the host: two runs gave the same count to 0.01 %. The base has `tools` (1,529,112 bytes, 1,262 procs, 350 M instructions) and `ztcl.wasm` (271 M instructions). To record a new base after a change that makes the compile faster, run:

```sh
zig build compile-bench-exe -Doptimize=ReleaseFast
zig-out/bin/compile-bench -write tools/bench/compile-base.tsv -name tools tools/*.tcl tools/*/*.tcl tools/*/*/*.tcl -- zig-out/lib/ztcl.wasm
```
