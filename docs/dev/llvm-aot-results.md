# LLVM backend for `ztcl build --aot`: results of the spike

Branch `llvm-aot-spike`. Date: 2026-12-05.

## Recommendation

No go. On the procs of `bench/`, the LLVM code is from 7% slower to 10% faster than the tier 1 code of the current AOT target (AOT/LLVM from 0.93 to 1.10). The gate of the spike was a gain of 20%. The LLVM path also needs `zig` on the build machine, and one build is 0.12 to 0.20 s in place of 0.04 to 0.11 s. The code is 3% smaller. On loops, the JIT with tier 2 is up to 23 times faster than each AOT form. AOT of tier 2 code is the next thing to measure.

The cause is the shape of tier 1. The slow path of each instruction calls a helper and then goes back to the next instruction. So each instruction starts at a join with a helper call. At that join, LLVM must load each field again: the cell pointers, the compute limit, the epoch, the tags, and the words of the values. The templates load the same fields, so the optimizer of LLVM removes no load. The optimized IR of `sum` has 127 loads with type-based alias analysis (TBAA) and 127 loads without it, and the two objects have the same bytes.

## Method

1. `-Dllvm-aot` (off by default) adds the flags `--aot-llvm` and `--aot-llvm-tbaa` to `ztcl build`. The default build has no change.
2. `src/jit/llvm_ir.zig` writes one LLVM IR function for each `Code` that the verifier accepts. Each block follows a template of `src/jit/tier1_x64.zig`: the same loads and stores at the same layout offsets, the same checks in the same order, the same decrement of the compute limit, the same compare of the memory trip with the memory limit, and the same helper calls with the context, the address, and the depth. A failed check goes to the slow block of the instruction, which calls the helper of the whole instruction. A helper result above 1 goes to an error block that writes `ctx.pc` and `ctx.sp` and returns status 1. `lset_drop`, `lassign_drop`, and `str_eq_jump` call their helpers, with no inline form.
3. The function switches on `ctx.pc`, which `jit.enter` sets, so each entry of the AOT table is offset 0 of the function. The proc entry (address 0) is the first compare.
4. `src/cli/buildaot.zig` (`compileLlvm`) writes `.ztcl-llvm-aot/aot.ll` and runs `zig cc -target x86_64-linux -mcpu=baseline -O2 -c`. It reads the ELF object, refuses an object with a relocation of `.text`, and copies `.text` into the code region of the runtime. The symbol table gives the offset and the length of each function. Only x86-64 Linux has this form.
5. `--aot-llvm-tbaa` adds an access tag to each load and store: the context, the interpreter, the frame and its cells, the words of a Value, the header of a list object, and the `Code`. Two tags never reach the same bytes.
6. `tools/llvm-aot-bench.py` builds each script with `--no-jit`, `--aot`, `--aot-llvm`, and `--aot-llvm-tbaa` with one runner, so each program has the same runtime. It gives the median wall time of 5 runs of each form. `--repeat N` runs the last `puts` line of the script N times, so the time of the procs is large next to the start of the process.

Machine: Intel Core i7-6700K at 4.00 GHz, Linux 7.3.6. Runner: `zig build -Doptimize=ReleaseFast -Daot-region -Dllvm-aot`. LLVM: clang 22.1.8 of Zig 0.17.0.

## Times

Median of 5 runs, in milliseconds. "interp" is `ztcl --no-jit`. "JIT" is `ztcl` with tier 1 and tier 2. "prog interp" is a program of `ztcl build --no-jit`. "AOT" is `ztcl build --aot` (tier 1 templates). "LLVM" is `--aot-llvm`. "AOT/LLVM" above 1 means that LLVM is faster.

The three hot procs first, with `--repeat 30`:

| script | interp | JIT | prog interp | AOT | LLVM | LLVM+TBAA | AOT/LLVM |
|---|---:|---:|---:|---:|---:|---:|---:|
| sum | 522 | 45 | 520 | 236 | 253 | 255 | 0.93 |
| fib | 428 | 245 | 426 | 263 | 241 | 240 | 1.09 |
| nested | 710 | 235 | 727 | 398 | 392 | 411 | 1.02 |

The other scripts with procs, with `--repeat 5`:

| script | interp | JIT | prog interp | AOT | LLVM | LLVM+TBAA | AOT/LLVM |
|---|---:|---:|---:|---:|---:|---:|---:|
| dsum | 235 | 9 | 233 | 211 | 206 | 205 | 1.02 |
| foreach | 79 | 29 | 79 | 44 | 40 | 38 | 1.10 |
| dict | 103 | 85 | 102 | 91 | 84 | 83 | 1.08 |
| dictgrow | 358 | 343 | 361 | 326 | 337 | 338 | 0.97 |
| strbuild | 111 | 90 | 109 | 94 | 91 | 93 | 1.03 |
| readloop | 72 | 62 | 72 | 63 | 59 | 59 | 1.07 |

The `lsort_*` scripts, `thread_map.tcl`, `thread_pipe.tcl`, and `thread_tpool.tcl` have no proc, so `ztcl build --aot` compiles no function for them. `thread_tsv.tcl` is not measured.

`zig build bench` (the point procs) does not apply. A point proc runs as a vector program (`Program.run`) in the process, and `ztcl build --aot` does not compile it. One run of `zig build -Doptimize=ReleaseFast -Daot-region -Dllvm-aot bench` gives the same numbers as a build with no option: the fast path is 14.8 to 15.7 ns for each point, and the slow path is 128 to 219 ns for each point.

## Build time and code size

Build time is the wall time of one `ztcl build` of the script with `--repeat`, in seconds. Code is the bytes of AOT code in the region.

| script | AOT build s | LLVM build s | AOT bytes | LLVM bytes |
|---|---:|---:|---:|---:|
| sum | 0.04 | 0.17 | 2,906 | 2,665 |
| fib | 0.04 | 0.12 | 2,541 | 2,491 |
| nested | 0.04 | 0.15 | 5,583 | 5,667 |
| dsum | 0.06 | 0.15 | 3,879 | 3,532 |
| foreach | 0.05 | 0.20 | 5,528 | 5,540 |
| dict | 0.11 | 0.17 | 5,737 | 6,139 |
| dictgrow | 0.06 | 0.16 | 6,170 | 5,625 |
| strbuild | 0.06 | 0.15 | 2,892 | 2,761 |
| readloop | 0.06 | 0.17 | 5,451 | 5,438 |

On the 86 scripts of `tools/aot-build.sh`, the LLVM code is 761,503 bytes and the tier 1 code is 783,914 bytes (3% less). The largest program has 104,900 bytes of LLVM code and 113,767 bytes of tier 1 code.

## Agreement checks

Each check ran with the ReleaseFast runner of `-Dllvm-aot`.

| check | result |
|---|---|
| `tools/llvm-aot-agree.sh`: `--aot` and `--aot-llvm` programs of `tests/jit/*.tcl` and `bench/*.tcl`, with the same stdout, stderr, exit code, count of AOT functions, compute units, and memory count | 101 same, 0 differ, 289 AOT functions used. 1 script skipped: its build failed or a run went over 120 s. The tool does not print its name. |
| `AOT_FLAG=--aot-llvm tools/aot-build.sh`: LLVM programs against `--no-jit` programs and `ztcl`, a changed layout record, and no writable and executable page | 86 scripts, 302 AOT functions used, 0 failures, 0 programs that differ from ztcl |
| `tools/aot-build.sh`: the same with the tier 1 path | 86 scripts, 302 AOT functions used, 0 failures |
| `tools/aot-check.sh`: tier 1 bytes of the AOT target against the JIT (the default path) | 86 scripts, 1,208 functions checked, 0 failures |
| `tools/jit-diff.sh`: JIT against interpreter | 228 runs, 0 differ, 682 compute limits compared |
| `zig build test` (Debug) | pass. A first run under `nice` failed one test of `sysinfo`, which raises the priority of a child: the shell of `nice` does not permit that. |

The Debug runner gave two other memory counts in a first run of `llvm-aot-agree.sh` (`owned_lists.tcl` and `lsort_str.tcl`). The same program gives other memory counts from run to run there, because the time of a GC collection changes. `lsort_str.tcl` has no AOT function. The script now runs a program again 3 times before it reports a difference.

`tools/aot-check.sh` compares bytes of tier 1 with bytes of the JIT. It does not apply to the LLVM code, which has other bytes by design.

## What could change the result

These items are not measured.

- AOT of tier 2 code. On `sum` and `dsum`, the JIT with tier 2 is 5 to 23 times faster than each AOT form. Tier 2 keeps values in registers through a loop. Tier 2 code needs the kinds of the cells at compile time, so an AOT form needs guards and an exit to tier 1.
- Side exits in place of slow paths that go back to the next instruction. A slow path that returns to `vm.exec` removes the joins, and LLVM can then keep the cells and the compute limit in registers. `vm.runLoop` does not enter the code again after a fallback, so this change needs an entry at the loop heads.
- `-mcpu=native`. The spike uses `-mcpu=baseline`, as a program for other machines needs.

## Files

- `src/jit/llvm_ir.zig`: the IR generator.
- `src/cli/buildaot.zig`: `compileLlvm` and `compileAny`.
- `src/cli/buildcmd.zig`: the flags `--aot-llvm` and `--aot-llvm-tbaa`.
- `src/cli/main.zig`: `ZTCL_REPORT=1` gives the report line of a program.
- `tools/llvm-aot-bench.py`, `tools/llvm-aot-agree.sh`, and `AOT_FLAG` in `tools/aot-build.sh`.
