# Guard fusion (#1602)

This page has the measurements of the three stages of #1602: the split of the cold parts of `exec`, the bulk guard `guard_n`, and the copy of a closed proc with no guards.

## Method

- Build: `zig build -Doptimize=ReleaseFast`, Zig 0.17.0, x86-64 Linux (8 cores).
- Programs: `bench/sum.tcl`, `fib.tcl`, `foreach.tcl`, `nested.tcl`, `strbuild.tcl`, and `dict.tcl`.
- Modes: the interpreter (`--no-jit`), and the JIT with its default options (tier 1 and tier 2).
- Instructions: `valgrind --tool=callgrind`, the total `Ir` of the process and the `Ir` of the function `exec` (`vm.exec` with no named slots). The count of `Ir` is the same in each run of a program, so the tables have one run.
- Time: the median CPU time (user and system) of the whole process in 5 runs, after one run to warm the caches. The runs of the builds alternate, so a change of the load of the machine affects each build the same. A program runs for 2 to 30 ms, so a time change under 3 % is noise.
- The base is commit d37ebbab.

## Stage A: the cold parts of `exec`

The change moved these parts of the handlers of `exec` into functions with `noinline` and `@branchHint(.cold)`:

- `bin_vv`, `bin_vi`, `jf_vv`, `jf_vi`: the path for slots that do not hold two integers (`shimmer`, `readSlot`, `slowBinary`).
- `access` with `lindex`: the path for a value that is not a list or an index out of the list.
- `str_eq_jump`: the path for a value that is not a string, and `-glob`.
- `dict_update_drop`: the general command when the cell does not own the dict.
- `append`: the general command when the cell has no plain string.
- `Var.settleSlow` and `Interp.limitOut`, which LLVM inlined into each handler that reads a cell or uses a compute unit.

The machine code of `exec` became smaller: 16,441 bytes to 14,907 bytes for the code of a proc body, and 21,676 bytes to 19,275 bytes for named code. Its instructions became more:

| Program | Mode | Ir base | Ir A | Change | `exec` Ir base | `exec` Ir A | Change | Time base (ms) | Time A (ms) | Change |
|---|---|---|---|---|---|---|---|---|---|---|
| sum | interpreter | 251,602,875 | 281,603,048 | +11.9 % | 251,000,351 | 281,000,376 | +12.0 % | 18.2 | 21.2 | +16.7 % |
| sum | JIT | 19,830,341 | 19,830,472 | +0.0 % | 0 | 0 |  | 2.5 | 2.4 | -2.1 % |
| fib | interpreter | 151,625,192 | 159,151,638 | +5.0 % | 78,904,943 | 86,431,261 | +9.5 % | 15.2 | 15.9 | +4.5 % |
| fib | JIT | 93,929,406 | 93,929,551 | +0.0 % | 517 | 563 |  | 9.1 | 9.1 | +0.6 % |
| foreach | interpreter | 195,204,265 | 214,404,769 | +9.8 % | 194,303,187 | 213,503,511 | +9.9 % | 16.2 | 18.7 | +15.8 % |
| foreach | JIT | 46,422,658 | 46,422,824 | +0.0 % | 0 | 0 |  | 6.5 | 6.5 | -0.2 % |
| nested | interpreter | 300,817,906 | 331,677,540 | +10.3 % | 291,682,409 | 322,749,421 | +10.7 % | 29.6 | 33.9 | +14.7 % |
| nested | JIT | 65,195,066 | 64,561,716 | -1.0 % | 0 | 0 |  | 14.2 | 14.2 | +0.0 % |
| strbuild | interpreter | 284,786,120 | 300,776,150 | +5.6 % | 201,369,099 | 217,359,036 | +7.9 % | 22.6 | 24.0 | +6.2 % |
| strbuild | JIT | 219,964,257 | 220,464,417 | +0.2 % | 0 | 0 |  | 18.9 | 18.7 | -1.2 % |
| dict | interpreter | 250,359,650 | 260,962,249 | +4.2 % | 132,608,750 | 143,200,302 | +8.0 % | 21.3 | 22.7 | +6.5 % |
| dict | JIT | 170,170,224 | 170,173,214 | +0.0 % | 0 | 0 |  | 17.3 | 17.5 | +0.6 % |

`exec` runs more instructions in each program in the interpreter. The JIT modes do not run `exec` in the loops, and their counts stay the same. The machine code shows the cause: with the calls of the cold functions, LLVM keeps the address of the instruction and a register of the frame on the stack, so each dispatch has one more load and one more store. The spike of #130 saw the same effect: a change of one handler changes the register allocation of all of `exec`.

The parts in three groups, each measured on its own on the base (the change of the total `Ir` of the interpreter):

| Group | sum | fib | foreach | nested | strbuild | dict |
|---|---|---|---|---|---|---|
| `bin_vv`, `bin_vi`, `jf_vv`, `jf_vi` | +2.0 % | +1.1 % | +1.6 % | +0.9 % | +0.9 % | +0.5 % |
| `settleSlow`, `limitOut` | -0.8 % | +0.6 % | +2.8 % | -1.1 % | -0.2 % | -1.0 % |
| `lindex`, `str_eq_jump`, `dict_update_drop`, `append` | -0.4 % | +0.6 % | +1.4 % | -0.1 % | +0.4 % | -1.3 % |
| The second and the third group together | +11.9 % | +5.2 % | +9.8 % | +10.3 % | +5.8 % | +4.9 % |

No group gains on each program, and two groups that each gain a little on `sum` lose 12 % together. So stage A changes no code. The next stages measure against the base.

## Stage B: the bulk guard `guard_n`

`Compiler.finish` replaces the first check of each run of two or more adjacent checks (`step` or `guard`) with `guard_n`. `b` is the count of checks in the run. The other checks of the run stay in their places, so the layout of the code, the jump targets, the cold blocks, and the ranges of the error trace do not change. `x` 1 marks a first check that is a `guard`, and `a` is then the address of its cold block.

The fast path of `guard_n` is one test of the epoch, of the memory trip point, and of the compute limit for the `b` checks. It uses `b` compute units and goes to the instruction after the run. When one of the tests fails, `guard_n` does the first check of the run alone, with its own cold block, and goes on at the next instruction. That instruction is the second check of the run. So near the compute limit the checks use their units one at a time, and the limit stops at the same command as before.

The memory trip point does not move. The checks of a run are adjacent, so no instruction between them allocates. The memory count at each check of the run is the same as at the first check.

The tiers:

| Tier | What it does with `guard_n` |
|---|---|
| Interpreter (`exec`) | The fast path and the slow path above. |
| JIT tier 1, x86-64 and arm64 | The fast path in machine code: a compare of the epoch, a compare and a subtraction of the limit, a compare of the trip point, and a jump to the end of the run. The slow path is the code of the first check, with its helper and its cold block. |
| AOT target | The same code as tier 1. `tools/aot-check.sh` compares the bytes. |
| JIT tier 2 | Splits it back: `guard_n` is its first check, and the next checks of the run stay. Tier 2 counts each check, as before. |
| wasm compiler (`src/wasm_aot/`) | Splits it back, as tier 2 does. |
| Verifier | Accepts `guard_n` with `b` at least 2, a run of `b` checks in the code, and a cold block for `x` 1. |

With the JIT, the counts of `Ir` change by 1 % or less, because the loops of the programs run in machine code of tier 2.

| Program | Mode | Ir base | Ir B | Change | `exec` Ir base | `exec` Ir B | Change | Time base (ms) | Time B (ms) | Change |
|---|---|---|---|---|---|---|---|---|---|---|
| sum | interpreter | 251,602,875 | 213,610,239 | -15.1 % | 251,000,351 | 213,000,327 | -15.1 % | 18.2 | 16.7 | -8.5 % |
| sum | JIT | 19,830,341 | 19,822,717 | -0.0 % | 0 | 0 |  | 2.5 | 2.4 | -1.7 % |
| fib | interpreter | 151,625,192 | 148,719,100 | -1.9 % | 78,904,943 | 75,991,539 | -3.7 % | 15.2 | 14.9 | -1.9 % |
| fib | JIT | 93,929,406 | 92,964,528 | -1.0 % | 517 | 497 |  | 9.1 | 9.2 | +1.2 % |
| foreach | interpreter | 195,204,265 | 187,811,881 | -3.8 % | 194,303,187 | 186,902,954 | -3.8 % | 16.2 | 15.2 | -6.1 % |
| foreach | JIT | 46,422,658 | 46,423,289 | +0.0 % | 0 | 0 |  | 6.5 | 6.5 | -0.8 % |
| nested | interpreter | 300,817,906 | 259,561,560 | -13.7 % | 291,682,409 | 250,625,395 | -14.1 % | 29.6 | 27.3 | -7.8 % |
| nested | JIT | 65,195,066 | 64,989,142 | -0.3 % | 0 | 0 |  | 14.2 | 14.5 | +2.1 % |
| strbuild | interpreter | 284,786,120 | 273,293,451 | -4.0 % | 201,369,099 | 189,869,057 | -5.7 % | 22.6 | 22.0 | -2.8 % |
| strbuild | JIT | 219,964,257 | 219,964,852 | +0.0 % | 0 | 0 |  | 18.9 | 18.9 | -0.4 % |
| dict | interpreter | 250,359,650 | 234,567,472 | -6.3 % | 132,608,750 | 116,808,706 | -11.9 % | 21.3 | 20.3 | -4.9 % |
| dict | JIT | 170,170,224 | 170,148,639 | -0.0 % | 0 | 0 |  | 17.3 | 17.7 | +1.9 % |

The interpreter gains on each program. The gain is largest on `sum` and `nested`, where each loop has a run of two checks (`set` and its `expr`). `fib` gains least, because the call of the proc is most of its work.

### Checks of stage B

- `zig build test`: pass. New tests compare each compute limit of `guard_n` with the single checks, check a guard in a run, and check a rename by a limit command of a child interp between two checks.
- Each compute limit from 0 to the total of each script of `tests/jit/sweep/`, and with no limit for `tests/jit/`: 870 runs, the same output, error, compute count, and memory count as the base, with the interpreter and with the JIT.
- `tools/suite.sh -a` with the suite runner: 38,925 passes, the same as with `-j`. `tools/suite-check.tcl` finds no file with fewer passes than `docs/dev/suite-counts.tsv` (38,814).
- `tools/jit-diff.sh` (ReleaseSafe): 0 scripts differ.
- `tools/aot-check.sh`: 86 scripts, 1,208 functions, 0 failures.
- `tools/jit-perf.sh --check off`: each program ok.
- `zig build wasm` and `node tools/wasm-web.mjs`: ok.
- `docs/debug/slow.md` shows the new disassembly, and `tests/debug-examples.sh` passes.

## Stage C: the copy of a closed proc

A closed proc runs only inline forms and calls of procs with a literal name. Its body has no `eval_cmd`, `word`, `node`, or `probe` outside the cold blocks, and no call of `eval`, `uplevel`, `rename`, or `trace`. The test build gave such a proc a copy of its instructions, with the same layout:

- A block is a straight run of pushes, loads, stores, `incr`, integer `bin_vv` and `bin_vi`, and checks, with no jump target after its first instruction. A jump or `ret` ends it.
- The first check of a block became a `guard_n` for each check of the block. It tested the epoch, the trip point, and the limit one time, and used the units of each check of the block. The other checks of the block used no units.
- A typed instruction of a block (a store, `incr`, `bin_vv`, `bin_vi`) whose fast path did not apply left the copy. `exec` gave back the units of the checks of the block that did not run, and the guarded code went on at the same position. An error gave them back too.
- `runLoop` entered the copy at position 0 of a proc body when the interpreter ran it.

The copy was exact: at each compute limit of the 870 runs above, the output, the error, and the compute count were the same as with stage B. The memory count was larger by the size of the copy.

It did not pay. The copy runs in its own instance of `exec`, with each handler, and the change of the handlers changed the register allocation of the guarded `exec` too:

| Program | Mode | Ir B | Ir C | Change | `exec` Ir B | `exec` Ir C | Change | Time B (ms) | Time C (ms) | Change |
|---|---|---|---|---|---|---|---|---|---|---|
| sum | interpreter | 213,610,239 | 189,616,086 | -11.2 % | 213,000,327 | 189,000,360 | -11.3 % | 16.7 | 14.7 | -11.5 % |
| sum | JIT | 19,822,717 | 19,828,521 | +0.0 % | 0 | 0 |  | 2.4 | 2.4 | -1.2 % |
| fib | interpreter | 148,719,100 | 150,788,720 | +1.4 % | 75,991,539 | 75,870,159 | -0.2 % | 14.9 | 15.3 | +2.6 % |
| fib | JIT | 92,964,528 | 92,970,472 | +0.0 % | 497 | 498 |  | 9.2 | 9.1 | -0.5 % |
| foreach | interpreter | 187,811,881 | 190,719,181 | +1.5 % | 186,902,954 | 189,803,093 | +1.6 % | 15.2 | 16.2 | +6.8 % |
| foreach | JIT | 46,423,289 | 46,430,445 | +0.0 % | 0 | 0 |  | 6.5 | 6.5 | +0.3 % |
| nested | interpreter | 259,561,560 | 256,342,489 | -1.2 % | 250,625,395 | 246,475,035 | -1.7 % | 27.3 | 28.0 | +2.8 % |
| nested | JIT | 64,989,142 | 64,992,596 | +0.0 % | 0 | 0 |  | 14.5 | 14.6 | +0.7 % |
| strbuild | interpreter | 273,293,451 | 278,297,739 | +1.8 % | 189,869,057 | 194,869,093 | +2.6 % | 22.0 | 22.0 | +0.2 % |
| strbuild | JIT | 219,964,852 | 219,969,094 | +0.0 % | 0 | 0 |  | 18.9 | 18.7 | -1.1 % |
| dict | interpreter | 234,567,472 | 257,574,317 | +9.8 % | 116,808,706 | 139,808,747 | +19.7 % | 20.3 | 22.1 | +9.1 % |
| dict | JIT | 170,148,639 | 170,155,433 | +0.0 % | 0 | 0 |  | 17.7 | 17.9 | +1.4 % |

Only `sum` gains, by 11 %. Four programs lose up to 10 % of `Ir`. In `dict`, the guarded `exec` runs 20 % more instructions with the same bytecode. This is the effect of stage A again: a change in `exec` moves the cost of every handler. Stage B already removes most of the checks that the copy can remove, because the checks of a straight run are mostly adjacent. So the pull request of stage C stays a draft, as a record. A later try can run the copy in a separate, small loop.
