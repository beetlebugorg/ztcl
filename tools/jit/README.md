# JIT tools

The checks of the JIT, of the AOT target, and of compiled point procs. The JIT and the interpreter must give the same output, errors, compute units, and memory count for each script (rule 10 of AGENTS.md). Run `jit-diff.tcl` after each change to `src/vm.zig` or `src/jit/`. A Debug `ztcl` program fails some scripts of `tests/jit/` on depth, so build with `-Doptimize=ReleaseSafe` for a full run.

## jit-diff.tcl

Compares the JIT with the interpreter on each script of `tests/jit/`, `tests/mem/`, and `bench/`. Each script runs with `--no-jit`, with the JIT at threshold 0, and with the default threshold. The tool compares stdout, stderr, the compute units, and the memory count.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-diff.tcl [--stress] [-t] [-r runner] [-x extra-flags] [script ...]
```

A run on one script (`tests/jit/bytes_form.tcl`):

```text
scripts: 2 runs compared, 0 differ
total: 0 differ
```

## jit-scan.tcl

Checks the security rules of the JIT that need the `ztcl` program: no script constant in the code, the bounds of a proc, and more. The top of the tool lists each rule.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-scan.tcl [-r runner]
```

Not run here: it needs the suite runner (`zig build -Doptimize=ReleaseSafe -Dtcl-api=8.6 suite-runner`). With no suite runner it prints `maps: the suite runner exists: FAIL`.

## jit-asm-golden.tcl and jit-asm-a64.tcl

Makes the golden table of the x86-64 or the AArch64 assembler of the JIT (`src/jit/x64_golden.zig`, `src/jit/a64_golden.zig`) with `zig cc` as the reference assembler. `--check` fails when the table differs. `jit-asm-a64.tcl` is the AArch64 part, and `jit-asm-golden.tcl` runs it.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-asm-golden.tcl [--check | --random N] [--arch aarch64]
```

The end of `--check`:

```text
rows: 9205
golden table: same
```

## aot-check.tcl

Checks the AOT target of the code generators of tier 1 (`src/jit/aot.zig`) on each script of `tests/jit/`. The AOT code of each function must have the bytes of the JIT code, and two runs must give the same code.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/aot-check.tcl [runner] [script ...]
```

```text
aot-check.tcl: 88 scripts, 1274 functions checked, 0 failures
aot-check.tcl: tier 1 without tier 2: 1075613 bytes of code for 15600 instructions, 68 bytes each
```

## aot-build.tcl

Checks `ztcl build --aot` on each script of `tests/jit/`. A program with AOT code must give the same output as a program with no AOT code, and as a program with a changed layout record.

```sh
zig build -Daot-region -Doptimize=ReleaseSafe
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/aot-build.tcl [--keep] [runner]
```

Not run here: it needs a build with `-Daot-region` and about 1 GB of temp files. `--keep` keeps the temp folder.

## jit-census.zig

The census of loops for tier 2. For each script it puts each loop in a class: `int` (only integer instructions of tier 2), `calls` (also calls of helpers), or `no`. `--plan` prints the tier 2 plan of each loop.

```sh
zig build jit-census -- SCRIPT ...
```

It prints a line for each script and the totals. The end of a run on `bench/*.tcl`:

```text
bench/thread_tsv.tcl: int 0 calls 0 no 0
total: int 0 calls 11 no 2
first instruction outside the integer set: guard_n=10 foreach_next=2 jf_vv=1
```

## jit-hot.zig

Prints the hot machine code of the JIT from samples of `perf`. `ztcl --jit-dump DIR` writes the bytes of each compiled function, and its address, its length, and its tier in `fn-N.at`. `perf script -F ip` gives the sampled addresses. The tool gives the shapes of the blocks with the most samples over all pairs, then the code of the hot functions with the samples of each instruction.

```sh
perf record -e cycles:u -c 5003 -o perf.data -- zig-out/bin/ztcl --jit-dump DIR script.tcl
perf script -i perf.data -F ip > ips
zig build jit-hot -- DIR ips [DIR ips ...] [--top N] [--code N]
```

The first lines of a run on `bench/sum.tcl`:

```text
samples: 75, in JIT code: 50 (tier 1 0, tier 2 50), functions: 2

block shapes by samples (samples, % of JIT, static count, instructions):
      13  26.0% x1      5: mov r10, rax ; mov rax, r8 ; add rax, rdx ; mov r8, rax ; jmp ;
```

## jit-prove.zig and rules/x64.rules

Proves each rule of `rules/x64.rules`: the code of a rule in the back end of x86-64 and the code that it replaces give the same exit, registers, flags, and memory for each input. The tool runs both sequences on symbolic inputs of 64 bits, builds an and-inverter graph, and runs its own SAT solver (`sat.zig`) on the difference. It then runs both sequences on the CPU on random inputs. A rule with `expect fail` is a wrong rule that must not prove. The top of `jit-prove.zig` gives the model and the format of the rules. `rules/x64.proof` is the log of the last run.

`rules/a64.rules` has the rules of the arm64 back end, with the line `arch a64` in each rule. The model has the registers x0 to x30 and the flags N, Z, C, and V, with the same model of memory and the same solver. The CPU test of an arm64 rule needs an arm64 host, so on x86-64 the tool proves the rule and skips the CPU test. `rules/a64.proof` is the log of the last run. The rules `a64-flags-*` test the model of the flags against conditions that read only Z or only N.

```sh
zig build jit-prove -- tools/jit/rules/x64.rules [--rule NAME] [--hw N] [--log FILE]
```

```text
tier1-step: PROVED: UNSAT; 3996 nodes, paths 3 and 3; CPU: 20000 runs equal
```

`--search NAME` looks for a cheaper candidate of the reference of rule NAME with a stochastic search, as STOKE does. Each step makes one random change to the candidate. A cost table gives the cost of each instruction, and each of 1,024 random inputs with a wrong result adds 1,000. The search keeps a change when the cost goes down, and with a small chance when it goes up. Each candidate with no wrong input and a lower cost than the best one gets the full proof, and the tool prints each proven one. `rules/x64-search.rules` has the targets: hot shapes from jit-hot.zig with only a reference. `--iters N` (20,000), `--len N` (8), and `--seed N` set the search. The rule `tier2-compare-jump` came from this search.

```sh
zig build jit-prove -- tools/jit/rules/x64-search.rules --search search-compare-jump
```

## jit-probe.zig

Prints the state of the executable memory of the JIT on this system. CI runs it on each runner, so the log shows the form of the JIT there, or the reason that it is off.

```sh
zig build jit-probe
```

```text
jit-probe: built=true selfTest=true region=pages failure=none errno=0
```

## point-wasm-diff.tcl

Compiles each fixed point proc of `tests/point/` to a module with SIMD and to a scalar module, and compares each module with `Program.run` and `point.runSlow`. `--wasmtime` also runs each module in wasmtime.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/jit/point-wasm-diff.tcl [--wasmtime]
```

Not run here: it runs `zig build` and `zig build point-rt`, and needs Node.js.

## point-wasm-ref.zig and point-rt-ref.zig

The native sides of `tests/web/point-wasm-diff.mjs` and `tests/web/point-rt-diff.mjs`. They read input records and write the outputs of the native code, for the comparison with the wasm modules. `zig build point-rt` builds them. They are not tools to run by hand.
