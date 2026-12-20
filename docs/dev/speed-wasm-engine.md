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

Next, in order of the gain:

1. Guard pages: reserve 4 GiB plus a guard for each memory and drop the bounds checks. This needs a signal handler that turns a fault into a trap, so it is a decision for an embeddable library.
2. SIMD: the Wasm SIMD instructions inline (the interpreter has no SIMD yet).
3. Fewer saves of locals around a call: save only the locals that are live after it.
4. Write the code straight into the region (`Asm.initFixed` and `Region.beginWrite` of the work on the compile time).
