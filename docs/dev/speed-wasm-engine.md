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

Times in ms.

| Kernel | Native | wasmtime | Interpreter | JIT before | JIT now | Now / native |
|---|---:|---:|---:|---:|---:|---:|
| `loop` | 554 | 805 | 11,521 | 1,402 | | |
| `matmul` | 354 | 1,432 | 99,254 | 6,207 | | |
| `hash` | 268 | 252 | 3,189 | 452 | | |
| `sort` | 533 | 688 | 17,173 | 2,004 | | |
| `interp` | 539 | 841 | 15,806 | 1,868 | | |
| `strsearch` | 360 | 463 | 17,126 | 1,519 | | |
| `fib` | 67 | 166 | 1,687 | 227 | | |

Compile time of the JIT ("before"): 1 to 8 ms for each kernel module (`sort` 8.4 ms).

## Steps

| Step | What changed | Checks |
|---|---|---|
| 1 | The bench: the kernels, `wasm-bench`, the floor. | |
