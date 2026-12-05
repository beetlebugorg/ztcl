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
