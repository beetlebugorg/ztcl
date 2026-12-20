# Speed: ideas from basic block versioning (ztcl#2469)

This page has the results of five ideas for the speed of the interpreter and of the JIT. The ideas come from the papers and the blog of Maxime Chevalier-Boisvert (lazy basic block versioning, inline caches, the interpreter of a VM, value tagging). The page uses the ideas and the published numbers only. ztcl has no code of these sources. `docs/references/jit.md` credits them.

## The method

- **Instruction counts.** `tools/bench/jit-perf.tcl --show [flags]` counts the user instructions of the `ztcl` program on each script of `bench/` with `perf stat -e instructions:u`. The three modes are `--no-jit` (the interpreter), `--no-jit-tier2` (tier 1 only), and no flag (tier 1 and tier 2). A count does not change with the load of the host, so it is the first measure.
- **Wall times.** 11 runs of each script, with the builds of the two sides interleaved, one thread, and the median. The host had other builds during the runs, so a difference below 3% is noise.
- **Builds.** ReleaseFast for the numbers. The Debug build of `zig build -Dcext=true` for `zig build test`, `tools/jit/jit-diff.tcl`, the suite, and `tools/jit/aot-check.tcl`.
- **Compile time.** `--jit-stats` gives the bytes of code. The compile time of tier 1 is the time of `jit.maybeCompile`.
- **Rule 10.** Each change keeps the output, the errors, the compute units, and the memory count of each script equal in the interpreter, tier 1, and tier 2. `jit-diff` checks it on `tests/jit/`, `tests/mem/`, and `bench/`.

## Idea 2: inline caches for command lookup and method dispatch

ztcl had the caches of this idea before this work:

- A command site (`Cmd`) keeps its command with the epoch of the command table and a mark of the namespace (`Interp.resolve`, `src/interp/resolve.zig`). A rename, a new proc, a namespace path, or an `unknown` handler changes the epoch. A site with a name word that is not a literal keeps the last names in a small list, and the interpreter has a table of 64 recent dynamic names (`dyn_names`).
- Tier 1 checks the cache of the site inline: the command, the epoch, and the namespace, then a direct call of the proc (`invoke` of `tier1_x64.zig`).
- TclOO keeps the call chains of a method name for each object, or for each class of plain objects, valid for one epoch of the TclOO state (`oo.invoke`).

A profile of the ReleaseFast build (`perf record`, cycles) shows where the lookup is still hot:

| Script | Lookup functions | Their share |
|---|---|---|
| `bench/ideas/calls.tcl` | `findCommand`, the hash map of the commands, `Wyhash.hash` | 10.8% |
| `bench/ideas/oo.tcl` | `oo.invoke`, `eqlBytes` of the chain cache, `resolve`, `siteCommand` | 17% (`oo.invoke` 10.2%, `eqlBytes` 3.8%) |
| `bench/ideas/structs.tcl` | `findCommand`, the hash map, the hash | 1.9% |
| `bench/fib.tcl`, `bench/sum.tcl` | none above 0.5% | |

In `calls.tcl`, the lookups come from calls with no site: `lsort -command`, `uplevel` of a list, and `apply` through `{*}`. These calls went to `findCommand` at each call. The change gives them the table of recent dynamic names of `resolve` (`Interp.wordCommand`): the address and the length of the name string, the epoch, and the mark of the namespace. A collection clears the table, so an address in the table is never the address of another name. The shared code of the interpreter has the change, so the WebAssembly build has it too.

In `oo.tcl`, the method lookup already hits its cache. The cost is in the links of the declared variables (`oo.linkDeclared`, 11%) at each call, and in `oo.run`. A cache of the call site does not remove that work.

Instruction counts of the `ztcl` program (ReleaseFast, default mode) and of the WebAssembly build (`node`, `perf stat` of the whole process, `zig-out/lib/ztcl.wasm` through `web/ztcl.mjs`). The WebAssembly build has no clock, so `calls.tcl` runs there with `clock microseconds` replaced by 0:

| Script | Native before | Native after | Change | Wasm before | Wasm after | Change |
|---|---:|---:|---:|---:|---:|---:|
| `bench/ideas/calls.tcl` | 1,711,008,128 | 1,581,301,357 | -7.6% | 6,250,753,015 | 5,416,076,340 | -13.4% |
| `bench/ideas/structs.tcl` | 3,499,776,944 | 3,402,789,082 | -2.8% | | | |
| `bench/ideas/oo.tcl` | 1,336,426,051 | 1,337,559,879 | +0.1% | | | |
| `bench/real/forth.tcl` | 10,280,804,111 | 10,272,307,971 | -0.1% | | | |
| `bench/sum.tcl` | | | | 1,316,841,189 | 1,314,890,757 | -0.1% |
| `bench/fib.tcl` | | | | 1,038,409,381 | 1,045,004,259 | +0.6% |

The counts of `bench/*.tcl` in `jit-perf.tcl` change by less than 0.1% in each mode: these scripts call no command by a word list. The wall times of the host varied by up to 12% between runs, so the instruction counts are the result. Commit: "Cache the command of a call with no site by its name word".

## Idea 1: block versions in tier 1

`src/jit/ctx.zig` has the facts of a version: a stack place holds an integer, the value of the cell of a slot is an integer, and the cell of a slot is a plain value cell with no link. `ctx.after` gives the facts after the fast path of an instruction. The templates of `tier1_x64.zig` leave out each tag check that a fact proves:

- The code of each instruction at its label is the generic version. It starts with no facts, so each slow path, each entry of `jit.enter`, and each exit of tier 2 goes there with no change.
- An edge into a loop head with facts goes to a version of the head for those facts, made at the first such edge. A version goes on to the next instruction, and to each branch target in the loop, with the facts after its instruction. It ends with a jump to the generic code where the facts are gone. Each instruction has at most 4 versions.
- `ctx.prune` keeps only the facts that one of the next 6 instructions reads before a write of the same place, so two edges that differ in a fact that no instruction reads share one version.
- In a version, a cell with a link or with another tag leaves for the generic code of the instruction, before any effect of the instruction. So a cell that passes the check is the plain cell of its slot, and the next read of the slot in the version needs no check of the tag of the cell.
- Each instruction that calls a helper on its fast path clears the facts: a helper can run a script, which can link a slot, add a trace, or write a cell. A store of a value that is not an integer clears the integer facts of each slot, because two slots can have one cell.
- The validator of the bytecode (`docs/dev/spec.md`, fact 5) proves that the state of `foreach_next` is the list and the index of `foreach_init`. The two tag checks of each pass of `foreach_next` in tier 1 are gone with no fact.

The first form made versions at each edge with facts, also outside loops. It removed the same checks in the loops, and it made the compile of tier 1 40% to 70% more instructions and the code of a proc with a loop up to 59% larger. Versions only in loops keep the gain of the loops.

Instruction counts, ReleaseFast. Tier 1 is `--no-jit-tier2`, and the default mode has tier 2:

| Script | Tier 1 before | Tier 1 after | Change | Default before | Default after | Change |
|---|---:|---:|---:|---:|---:|---:|
| `sum` | 75,082,723 | 54,154,371 | -27.9% | 11,213,016 | 11,269,142 | +0.5% |
| `foreach` | 80,215,462 | 76,054,005 | -5.2% | 45,730,566 | 45,765,497 | +0.1% |
| `nested` | 176,412,586 | 172,460,574 | -2.2% | 175,874,252 | 175,918,065 | +0.0% |
| `strbuild` | 230,255,468 | 229,280,449 | -0.4% | 228,840,473 | 228,861,164 | +0.0% |
| `dict` | 199,142,558 | 198,386,760 | -0.4% | 225,882,715 | 225,927,235 | +0.0% |
| `readloop` | 69,281,731 | 69,714,698 | +0.6% | 81,908,047 | 81,944,949 | +0.0% |
| `dsum` | 234,139,273 | 234,203,510 | +0.0% | 18,443,666 | 18,511,555 | +0.4% |
| `fib`, `dictgrow`, `listops`, `lsort_*` | | | within 0.1% | | | within 0.1% |

The interpreter (`--no-jit`) does not change. In the default mode, tier 2 compiles the hot loops of `bench/`, so the versions of tier 1 run only for the first passes. The +0.4% and +0.5% of `dsum` and `sum` are the compile of the versions and those passes together; this page does not split them. The wall times of the host varied by more than the change (the medians of 11 interleaved runs of tier 1 gave -20% for `sum` and from -2% to +14% on the others, with a load average of 13 to 24).

The checks that the templates left out, counted at the compile (`--jit-stats`, line `jit versions=`), tier 1:

| Script | Versions | Checks removed | Checks kept |
|---|---:|---:|---:|
| `sum` | 20 | 18 | 16 |
| `dsum` | 18 | 9 | 21 |
| `nested` | 7 | 5 | 22 |
| `dict` | 6 | 4 | 17 |
| `foreach` | 6 | 3 | 8 |
| `fib` | 0 | 0 | 7 |

The compile, with `tools/bench/compile-bench.zig` of the work on the compile time on the cards app of ztk (490,379 bytes, 869 procs, medians of 11 runs). Minstr is the user instructions of all phases of the compile, the measure that does not change with the load:

| | Code bytes of tier 1 | Minstr | Tier 1, ms |
|---|---:|---:|---:|
| Before | 4,928,531 | 250.3 | 60.2, 79.7 |
| After | 4,966,149 (+0.8%) | 270.0 (+7.9%) | 61.2, 86.1 |

On the 121 scripts of `tests/jit/` (`tools/jit/aot-check.tcl`), the code of tier 1 is 71 bytes for each instruction, against 68 before (+4.6%). The worst case is a script of 2,000 procs, each one a loop: its compile is 21% more instructions.

The arm64 templates do not read the facts yet. The facts module has no code of a target, so `tier1_a64.zig` and `wasm_aot/gen.zig` can use it.

## Idea 3: the interpreter

The bytecode already has the fused forms of this idea: `bin_vv` and `bin_vi` (an operation on two slots or a slot and a literal), `jf_vv` and `jf_vi` (a compare and a branch), `incr` with its step in the instruction, `store_pop`, `str_eq_jump` (a compare and a branch for `switch`), and `guard_n` (the checks of a run of inline commands in one test). The gap between the interpreter and tier 1 gives the most that a change of the dispatch can win, because tier 1 runs the same instructions with no dispatch and no decode:

| Script | Interpreter | Tier 1 | Tier 1 / interpreter |
|---|---:|---:|---:|
| `sum` | 161,971,272 | 75,082,723 | 0.46 |
| `foreach` | 176,790,992 | 80,215,462 | 0.45 |
| `fib` | 141,924,425 | 99,173,453 | 0.70 |
| `nested` | 259,321,573 | 176,412,586 | 0.68 |
| `readloop` | 105,479,336 | 69,281,731 | 0.66 |
| `dict` | 248,325,597 | 199,142,558 | 0.80 |
| `strbuild` | 263,160,862 | 230,255,468 | 0.87 |
| `dictgrow` | 586,618,578 | 556,600,563 | 0.95 |
| `listops` | 265,473,857 | 259,519,921 | 0.98 |
| `lsort_int`, `lsort_real`, `lsort_str` | | | 1.00 to 1.07 |

A register form of the bytecode removes the loads and stores of the value stack and part of the dispatches, and not all of them. The paper of Yunhe Shi, David Gregg, Andrew Beatty, and M. Anton Ertl, "Virtual Machine Showdown: Stack Versus Registers" (VEE 2005), reports about 47% fewer VM instructions with registers, about 25% more bytes of bytecode, and about 32% less time with a switch dispatch, on the Java VM. These numbers are from memory of the paper and were not checked again for this page. The median of the column above is 0.80: on half of the scripts of `bench/`, the dispatch is at most a fifth of the count, and the work is in the commands. With the published ratio, a register form wins at most about half of the gap: under 10% on the median script, and near 0 on `lsort_*`, `listops`, and `dictgrow`. The rule of this work is a gain of 10% on the median, so the register form is not built. Its cost is a second compiler, a second verifier, a new spec of the bytecode (`spec/vm.zs`), and new templates for tier 1, tier 2, and the WebAssembly code generator.

## Idea 4: the layout of values

`Value` is a tagged union of 24 bytes: two words of payload and a tag byte at offset 16 (`jit/layout.zig`). A copy is two 8-byte moves and one byte move. A tag test is one compare of a byte in memory with a constant, fused with its branch.

Tier 2 keeps the integers and the doubles of a hot loop in registers, with no tag in the loop: `sum` runs 11,213,016 instructions in tier 2 against 161,971,272 in the interpreter. Small integers with a tag in the low bit, or doubles in the payload with no box, change the code of the cold paths and of the interpreter, and so each command, each helper of the JIT, the C API, the garbage collector (which scans the words of values for pointers), and the WebAssembly layout of `wasm_aot/gen.zig`. The values of ztcl have no box for an integer or a double today: `.int` and `.double` hold the number in the payload. So the gain of the idea in other VMs, the removal of a heap object for each number, does not apply. The rest is the size of a copy (24 bytes against 8). The block versions of tier 1 (idea 1) give a measure of the cost of the tag tests themselves: the tests that they remove, with the cell loads that go with them, are 28% of the instructions of tier 1 on `sum`, 5% on `foreach`, and under 2.3% on the other scripts. Tier 2 already removes them in a hot loop. The change of the layout does not meet the bar of a measured gain, so this page records the measure and the work stops here.

## The WebAssembly build

The interpreter of the WebAssembly build is the same Zig code as the native interpreter, so the change of idea 2 is in both builds (the table of idea 2 has its counts). The block versions of idea 1 are a part of the JIT, which the WebAssembly build does not have.

Code in the WebAssembly build runs fast in two ways today:

- `ztcl compile --wasm` (`src/wasm_aot/`, `docs/dev/wasm-aot.md`) compiles the procs of a script ahead of time into functions of the runtime module, one function for each bytecode `Code`, with the design of tier 1: each instruction gives a fixed piece of WebAssembly code, an inline fast path for the integer math, the jumps, `load`, `store`, and `incr`, and a helper call for the rest. The runtime finds the function of a `Code` by the hash of its bytecode. The compile happens on the host before the run, and no module is made at run time.
- Point procs compile to a module of their own (`src/point_wasm.zig`).

So no WebAssembly code of a script is made at run time, and block versions have no run-time compile to join. In the ahead-of-time compiler, versions need these parts:

1. `wasm_aot/gen.zig` reads `jit/ctx.zig` (`after`, `prune`, and `Plan`), which has no code of a target.
2. A version is one more block of the dispatch loop of `gen.zig` (`br_table` over the blocks of a function), with the facts of its edge. Each inline path reads the facts and leaves out the tag tests, as `tier1_x64.zig` does.
3. The record of a function in the directory of `rt.zig` keeps one entry for each generic block, so `jit.enter` and the exits of the interpreter go to the generic code, as in tier 1.

A compile at run time in a browser needs the JS host to compile the bytes of a module and to add its functions to the table of the runtime (`WebAssembly.Module`, then `Table.grow` and `Table.set`), and an import for that call. `wasm-aot.md` names this mode as later work.

## One JIT: one IR, two front ends, three back ends

The parts that exist:

| Part | Input | Output | Files |
|---|---|---|---|
| Tier 1 | Tcl bytecode and the facts of `jit/verify.zig` | x86-64, arm64 | `jit/tier1_x64.zig`, `jit/tier1_a64.zig`, now with `jit/ctx.zig` on x86-64 |
| Tier 2 | One loop of Tcl bytecode, with a kind for each value (`jit/tier2.zig`) and the facts of `jit/tier2_lower.zig` | x86-64, arm64 | `jit/tier2_x64.zig`, `jit/tier2_a64.zig` |
| The ahead-of-time compiler | Tcl bytecode | WebAssembly | `wasm_aot/gen.zig` |
| The JIT of the wasm engine | The internal code of a guest module (`wasmrt/module.zig`) | x86-64, arm64 | `wasmrt/jit_x64.zig`, `wasmrt/jit_a64.zig` |
| Point procs | The vector program of `point.zig` | WebAssembly | `point_wasm.zig` |
| Assemblers and the executable region | | | `jit/x64.zig`, `jit/a64.zig`, `jit/mem.zig`, `wasm_out.zig` |

Each compiler reads its input and writes machine code at once. No two compilers share a form between the input and the code: the shared parts are the assemblers, the region, the layout probe, and the verifier.

The design of one JIT:

- **The IR.** A list of blocks for each function. A block has a key: its first instruction of the input and the facts of its edge (the `Ctx` of `jit/ctx.zig`, generalized to the kinds of tier 2: `int`, `double`, `list`, `any`). A block has ops on virtual registers with a kind, guards with an exit record (the place of each value at the boundary of the input instruction, as the exits of tier 2 have now), and calls of helpers. The compute units stay as ops (`units n`, `check`), so each back end counts them the same way.
- **The front end of Tcl.** It makes the blocks lazily from the bytecode with the facts of each edge, as the versions of `tier1_x64.zig` do now. A hot loop gets a second pass with the kinds of its cells: the plan of `tier2.zig`.
- **The front end of Wasm.** The types of Wasm are static, so a block needs no facts, and the front end is a direct translation of the internal code. The bounds checks of memory and the units of each loop are ops.
- **The back ends.** Linear scan over the virtual registers of a block (each block of the Tcl front end is short, and the loops of tier 2 already use a fixed set of registers), then the assembler of the target. The WebAssembly back end writes a function with `wasm_out.zig`, with the virtual registers as locals and the blocks in the dispatch loop of `gen.zig`.

Feasibility and cost:

- The exactness rules are the hard part, and they are the same in each back end: the compute units at the same instruction, the memory count, the errors, and the NaN bits of the interpreter. Each back end today has its own proof of them (`jit-diff`, the fuzzers, `aot-check`, the spec tests of Wasm). One IR gives one place for the rules and one set of tests of the IR, and each back end still needs its tests.
- Tier 1 must stay a one-pass compile, because the whole compile of an app is in the budget of about 100 ms (`/data/fx/speed-shared.md`: tier 1 is 41 ms of 66 ms on the cards app). An IR between the bytecode and the code adds a pass. The tier 1 of the IR must write the blocks and the code in one pass, with no allocation for each op.
- The size: the compilers of the table above have about 10,600 lines on this branch (tier 1 with `ctx.zig` 2,766, tier 2 4,901, `gen.zig` 878, the JIT of the wasm engine 1,300, `point_wasm.zig` 786). One IR with three back ends replaces most of them. The estimate is 8,000 to 10,000 lines, with no measure behind it, and the rewrite of the tests of each compiler.
- The Wasm front end is the smallest part: the internal code of `module.zig` has static types and a stack height at each instruction.

The first step: make the facts of a block a shared module with no target code (`jit/ctx.zig`), and use it in two back ends. This work does it for tier 1 on x86-64. The next step is the same facts in `wasm_aot/gen.zig` and in `tier1_a64.zig`, which gives the first measure of one block form in three targets.
