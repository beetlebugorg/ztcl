# The speed of the wasm engine (#2469)

This page has the floor, the times, and the gap of the wasm engine of `ztcl::wasm` on 7 compute kernels. It also lists the steps of the work on the JIT of x86-64 (`src/wasmrt/jit_x64.zig`) and the time of each step. [wasm-engine.md](wasm-engine.md) has the design of the engine.

## The kernels

The kernels are C programs in `tests/wasm/bench/`. Each one prints one number, so that the output of each tier and of the native program can be compared.

| Kernel | What it does |
|---|---|
| `loop` | Integer loops: the Collatz steps of 1 to 1,000,000. |
| `matmul` | A 256 x 256 matrix multiply of doubles, 30 times. |
| `hash` | FNV-1a over a 64 KiB buffer of xorshift bytes, 1,500 times. |
| `sort` | Quicksort of 2,000,000 int32 values. |
| `interp` | A small stack bytecode machine with a switch loop. |
| `strsearch` | A naive search of 6 patterns in 1 MiB of text, 4 times. |
| `fib` | Recursive calls: fib(35). |

Build each kernel two times:

```sh
zig cc -O2 --target=wasm32-wasi -o K.wasm K.c
zig cc -O2 -o K.native K.c
```

`zig build wasm-bench-exe` installs `wasm-bench`, `wasm-spec`, and `wasm-fuzz`. `wasm-bench -runs N -tier jit|interp|both FILE.wasm...` runs a WASI command module in the engine with a small WASI host of its own (standard output only), and prints the best time of N runs, the time of the compile, and the output. It fails when the two tiers give different output. `wasm-bench -dump FILE.wasm OUT` writes the machine code of the module to OUT, for `objdump -D -b binary -mi386:x86-64`.

## The method

- The floor is the native program of `zig cc -O2`. The native program can use the vector instructions of the CPU, and wasm 2.0 code with no SIMD cannot, so the floor of `matmul` is low.
- wasmtime 51 (Cranelift) is the reference of a fast engine. Its time is the whole process, with its start and its compile.
- The time of ztcl is the time of the call of `_start` in `wasm-bench`, the best of 3 runs (1 run for the interpreter). The compile time is the time of `jit.compile` for the whole module.
- The host: x86-64 Linux, 8 cores, with a load average of about 18 from other work. The times move by about 20 % from run to run.

## Floor, before, and now

Times in ms (the first measurement, wall time):

| Kernel | Native | wasmtime | Interpreter | JIT before |
|---|---:|---:|---:|---:|
| `loop` | 554 | 805 | 11,521 | 1,402 |
| `matmul` | 354 | 1,432 | 99,254 | 6,207 |
| `hash` | 268 | 252 | 3,189 | 452 |
| `sort` | 533 | 688 | 17,173 | 2,004 |
| `interp` | 539 | 841 | 15,806 | 1,868 |
| `strsearch` | 360 | 463 | 17,126 | 1,519 |
| `fib` | 67 | 166 | 1,687 | 227 |

The wall times move by 20 % or more on this host, so the steps use the user cycles of `perf stat -e cycles:u` (millions, one run each, the whole process). "Before" is the JIT of origin/main, "now" is commit d21883745.

| Kernel | Native | wasmtime | JIT before | JIT now | Before / native | Now / native |
|---|---:|---:|---:|---:|---:|---:|
| `loop` | 590 | 1,110 | 5,093 | 748 | 8.6 | 1.27 |
| `matmul` | 415 | 2,107 | 20,323 | 3,490 | 51.7 | 8.4 |
| `hash` | 397 | 428 | 1,690 | 450 | 4.3 | 1.13 |
| `sort` | 798 | 914 | 3,507 | 1,122 | 4.3 | 1.40 |
| `interp` | 700 | 1,220 | 7,484 | 1,635 | 10.8 | 2.33 |
| `strsearch` | 499 | 693 | 2,635 | 703 | 5.8 | 1.40 |
| `fib` | 135 | 311 | 905 | 319 | 5.7 | 2.35 |

The native `matmul` uses AVX2 (4 doubles for each instruction). The wasm module has no SIMD, so its floor in scalar code is about 2.5 times the native time. The rest of its gap is the 4 bounds checks in each pass of the inner loop: guard pages remove them.

## A real program: the SQLite shell

`wasm-bench -stdin q.sql sqlite-shell.wasm` runs the shell of SQLite 3.54 (1.46 MB, 2,002 functions) on a script that makes a table of 20,000 rows, an index, and 3 queries. The interpreter, the JIT, and wasmtime give the same rows.

| | Time |
|---|---:|
| Interpreter, run | 4,575 ms |
| JIT, run | 290 to 390 ms |
| JIT, decode + compile | 35 + 100 ms (165 ms under load) |
| wasmtime, whole process | 100 to 120 ms |

Compile time on the old JIT: decode 48 ms + compile 144 ms. The new JIT writes 5.1 MB of code for this module. `hIndirect` took 8.7 % of the run before the inline cache of `call_indirect`.

## Steps

| Step | Commit | What changed | Checks |
|---|---|---|---|
| 1 | 8f60c8467 | The bench: the kernels, `wasm-bench`, the floor. | |
| 2 | d3045d18c | One pass with a cache of registers: locals in registers, operands in registers, fused compare and branch, inline float and conversion code, the compute units in r14. | spec 0 fail, fuzz 0 differences, `zig build test` |
| 3 | 0486927ac | The depth check with the stack pointer, `select` as `cmov`, float compare and branch. | same |
| 4 | c79dac657 | A compare and its jump inside 32 bytes, loops on 32 bytes, free local registers as scratch, `br_table` cases straight to the target. `interp` 1,911 to 1,636. | same |
| 5 | dfb70cece | A fix: the scratch register of each flush is free again (SQLite ran out of registers). `-stdin` and a fixed clock in `wasm-bench`. | same, and SQLite |
| 6 | d21883745 | An inline cache for each `call_indirect`. | same |

| 7 | af55a06bc | The cache of registers moves to `jit_cache.zig`, shared by both targets. The x86-64 code goes straight into the region on Linux: the SQLite compile 100 to 82 ms. | same |
| 8 | 8acd9f87b | The arm64 JIT on the shared cache (below). | spec, fuzz, and `zig build test` on arm64 |
| 9 | 4c9ebac01 | Guard pages: no bounds check on a load, nor on an x86-64 store (below). | spec and fuzz with `-guard` on x86-64 and arm64 |
| 10 | | SIMD inline on both targets, and the hot `v128` locals in vector registers (below). | spec, fuzz with `-simd 1`, with and without `-guard`, on x86-64 and arm64 |

## arm64

The arm64 JIT has the same design on the shared cache: the integer locals in x25 to x28 and x12 to x15, the float locals in d8 to d15, the compute units in x24, a compare fused with its branch or its `csel`, the inline cache of `call_indirect`, and the division, the shifts, the float arithmetic, the rounding, and the conversions inline. Each function has its own trap stubs, because a conditional branch reaches only 1 MiB. The old arm64 JIT failed on the SQLite shell for this reason, so the engine ran it in the interpreter. The code goes straight into the region: `Region.beginWrite` on Linux, and the `MAP_JIT` write switch of the thread on macOS.

Times on a Raspberry Pi 5 (Cortex-A76, 4 cores, no other load), in ms. Native and the JIT are the best of 3 runs; the interpreter is 1 run. The Pi has no `perf` and no wasmtime.

| Kernel | Native | Interpreter | JIT before | JIT now | Before / native | Now / native |
|---|---:|---:|---:|---:|---:|---:|
| `loop` | 176 | 28,974 | 1,637 | 275 | 9.3 | 1.56 |
| `matmul` | 235 | 102,720 | 19,025 | 819 | 81 | 3.48 |
| `hash` | 214 | 9,201 | 773 | 209 | 3.6 | 0.98 |
| `sort` | 200 | 15,366 | 1,445 | 299 | 7.2 | 1.50 |
| `interp` | 228 | 37,669 | 4,285 | 454 | 18.8 | 1.99 |
| `strsearch` | 145 | 11,290 | 998 | 195 | 6.9 | 1.34 |
| `fib` | 52 | 4,833 | 339 | 97 | 6.5 | 1.86 |

The SQLite shell on the Pi: the interpreter 3,854 ms (also the time before, when the JIT failed), the JIT 143 ms, plus a decode of 32 ms and a compile of 43 ms.

Checks on arm64: the spec set of the `wasm-spec` check (core at fffc6e12, SIMD, exceptions, tail calls, relaxed SIMD), 53,180 pass and 32 fail with the JIT and the same with `-nojit` (the same as main on x86-64); `wasm-fuzz` seeds 1 to 3, 0 differences, on the Pi; `zig build test` for aarch64-linux under qemu. macOS has the type check only: a run on a Mac is open.

## Guard pages

Guard pages (`guard.zig`, [wasm-engine.md](wasm-engine.md#memory-model)) take the bounds check from each load, and on x86-64 from each store. A store of more than one byte on arm64 keeps its check. They are off by default; the embedder turns them on, and the `ztcl` program does. The same binary with and without `-guard`:

| Kernel | x86-64 checks (M cycles) | x86-64 guard | Pi 5 checks (ms) | Pi 5 guard |
|---|---:|---:|---:|---:|
| `fib` | 199 | 194 | 95.6 | 96.0 |
| `hash` | 413 | 402 | 209.3 | 206.6 |
| `interp` | 1,043 | 835 | 444.3 | 389.7 |
| `loop` | 698 | 696 | 275.0 | 268.9 |
| `matmul` | 2,515 | 1,750 | 819.0 | 672.8 |
| `sort` | 1,085 | 928 | 298.7 | 284.9 |
| `strsearch` | 664 | 550 | 194.6 | 184.3 |
| SQLite shell (ms) | 117.2 | 85.5 | 142.1 | 133.2 |

x86-64: the best of 9 runs of user cycles, on a host with other load. Pi 5: the best of 5 runs. The code of the SQLite shell is 17% smaller on x86-64 (5.23 to 4.33 MB) and 10% smaller on arm64 (4.86 to 4.39 MB).

Checks with guard pages: the spec set with `-guard`, 53,180 pass and 32 fail on x86-64 and on the Pi (the same as without); `wasm-fuzz -guard 1` seeds 1 to 3, 0 differences on both, with the hash of the memory after each trap; a unit test that compares the results, the traps, and the memory count of a script with guard pages on and off.

## SIMD

The kernels of `tests/wasm/bench/simd/` use the vector types of the C compiler (16 bytes), so the wasm module has SIMD (`zig cc -O2 --target=wasm32-wasi -msimd128`) and the native program has the same vector code (`zig cc -O2`). Each kernel prints a sum, and the sums of the native program, the interpreter, and the JIT are the same.

| Kernel | x86-64 native (M cycles) | JIT | JIT, guard | Interpreter | Pi 5 native (ms) | JIT | JIT, guard | Interpreter |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `dot` | 147 | 328 | 240 | 30,507 | 53 | 107.9 | 77.0 | 12,459.9 |
| `saxpy` | 182 | 323 | 199 | 35,474 | 55 | 131.8 | 112.2 | 17,403.9 |
| `matmul` | 52 | 191 | 134 | 24,803 | 29 | 65.5 | 48.9 | 8,828.2 |
| `bytesearch` | 50 | 93 | 72 | 7,792 | 19 | 42.1 | 41.5 | 4,892.1 |
| `blend` | 47 | 105 | 97 | 10,519 | 30 | 54.2 | 53.7 | 6,045.0 |

x86-64: the best of 3 runs of user cycles of the whole process, on a host with other load; the interpreter is 1 run. Pi 5: the native time is the best of 3 runs of the process, the JIT time the best of 3 runs in `wasm-bench`. With guard pages the JIT takes 1.1 to 2.6 times the cycles of native code on x86-64, and 1.5 to 2.2 times the time on the Pi. With guard pages the JIT is 108 to 185 times faster than the interpreter.

An operand can refer to the register of a `v128` local, with no copy at each `local.get`. On x86-64 with guard pages, this took `dot` from 51.0 to 36.8 ms and `saxpy` from 50.7 to 45.5 ms. The rest of the gap: the bounds checks on arm64 stores, a copy of a local register before each operation that writes its first operand on x86-64, and the address of each load in a scratch register.

Next, in order of the gain:

1. Fewer saves of locals around a call: save only the locals that are live after it.
