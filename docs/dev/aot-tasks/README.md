# Tasks of the AOT phase (issue #40)

This folder has the task list of phase 2 of [the static build](../static-build.md): the code of the JIT tiers, made at build time and put into the binary. Phase 1 (steps 1 to 4 of the static build) is the payload, the slot, and `ztcl build` with the interpreter and the JIT.

## What the code generators give now

A read of `src/jit/` on main of 2026-11-26 gives these facts. Each task starts from them.

- **The code has no absolute address.** Branches are PC-relative. A call of a helper is an indirect call through the table of helpers, and the code loads the address of the table from the context of `enter` (`ctxField("helpers")` in `src/jit/tier1_x64.zig`). Operands of the bytecode go to the helpers as the number of the instruction and the stack depth, not as addresses. So the code of tier 1 is position independent already. Task 05 checks this for each instruction, on x86-64 and arm64.
- **The offsets come from a probe at run time.** `src/jit/layout.zig` finds the byte offsets of `Value`, of the cell of a variable, and of the fields that the code reads, because Zig does not fix the layout of a tagged union. A build on one machine for another target cannot know these offsets from its own probe.
- **Tier 2 needs the types of live values.** `compileLoop` in `src/jit.zig` reads the kinds of the variables of the frame (int, double, or any) at the first tier up of a loop. At build time there is no frame.
- **The region is write-once memory.** `src/jit/mem.zig` copies each function into pages with `mprotect`, or into a `MAP_JIT` region on arm64 macOS. AOT code is in the text segment of the file, so it needs neither.

## Decisions of this plan

- **The layout record.** Each AOT runtime binary has a layout record in its slot: the output of `layout.probe` of that runtime, made by CI when it builds the runtime. The build reads the record from the runtime file and gives it to the code generators. At start, the runtime probes its layout again and compares it with the record. If they differ, the runtime uses no AOT code, and the program runs in the interpreter and the JIT. A wrong offset can never run.
- **Tier 1 first.** Tasks 05 and 06 compile tier 1 only. Tier 1 needs no type data, and each instruction keeps its helper. Tier 2 at build time comes in task 07, from a profile of a training run (`ztcl run --profile`), with the guards of the JIT. With no profile, a loop stays in tier 1.
- **The bytecode stays.** The payload keeps the bytecode of each proc and its hash. A proc gets its AOT entry only when the hash of its bytecode at start is the hash of the record, so a proc defined again, `eval` of a string, and `source` of a new file run in the interpreter and the JIT.
- **The same bytes in the CLI and the browser.** The AOT target of the code generators writes into a buffer and calls no system function, so `ztcl.wasm` gives the same code as the CLI (task 08).

## Tasks

| Task | Platform | Title | State |
|---|---|---|---|
| 05 | shared | The AOT target of the code generators: tier 1 code with no address of the build, the layout record, and a test that compares AOT code with JIT code on `tests/jit/` | done on the CPU of the host; the other CPU is in task 08 |
| 06 | macos, linux | The code region and the table in the runtime, the check of the layout record at start, and `ztcl build --aot`, checked with `tools/jit/aot-build.tcl` | done on arm64 macOS; on x86-64 Linux the ELF form links and CI runs `tools/jit/aot-build.tcl`; arm64 Linux links, with no run yet |
| 07 | shared | Tier 2 at build time from a profile, with the guards and the exits of the JIT | open |
| 08 | linux, macos, windows | arm64 Linux and macOS, then the Win64 calling convention for Windows x86-64, and the code generators in `ztcl.wasm` | open |

## The state of task 05

- `src/jit/aot.zig` makes the tier 1 code of a `Code` into a buffer. `tier1.zig` has one step, `generate`, for the JIT and for the AOT target, so the two give the same bytes.
- `layout.encode` and `layout.decode` give the layout record: the marker `ZTCLLAY`, a version byte, and each field of `Layout` in little endian.
- `tools/jit/aot-check.tcl` runs each script of `tests/jit/` with `--jit-aot-check`, tier 2 on and off, and compares the AOT code of each function with the code of the JIT. Then two runs of the script, each with the addresses of its own process, must give the same bytes for each function of tier 1 and tier 2. CI runs it on x86-64 Linux, arm64 Linux, and arm64 macOS.
- On 2026-11-29, 84 scripts and 1,154 functions gave no difference on arm64 macOS and on x86-64 Linux. Tier 1 with no tier 2 gives 14,317 bytecode instructions:

  | CPU | Bytes of code | Bytes for each instruction |
  |---|---|---|
  | arm64 | 959,640 | 67 |
  | x86-64 | 980,477 | 68 |
- The templates of the CPU of the host make the code. Code for the other CPU needs the templates of both CPUs in one build: task 08.

## The state of task 06

- `zig build -Daot-region` gives the AOT runtime: the `ztcl` program with the code region of 1 MiB in its text segment (`src/jit/aotregion.zig`). No data region is needed, because the code reaches the helpers through the context of `enter`.
- `ztcl build --aot` (`src/cli/buildaot.zig`) compiles each top-level `proc` with literal words of the scripts and of the embedded `.tcl` files, writes the code into the region, adds the table `.ztcl/aot` to the payload (`src/jit/aot.zig`), and signs the Mach-O file again. The build gets the layout record from `RUNTIME --jit-layout`, or from the file of `--aot-layout`.
- At start the runtime keeps the table when its layout record is the record of the probe and the hash of the code in the region is the hash of the table. `jit.prepare` gives a proc body its function of the table at its first call. The state of the JIT for the table maps no executable memory, so it works when `mem.selfTest` fails.
- With `--aot` the JIT is off for the other code of the program. AOT code and the JIT in one program is a later step: that program maps a JIT region.
- On 2026-11-29 on arm64 macOS, `tools/jit/aot-build.tcl` built the 84 scripts of `tests/jit/` with a ReleaseSafe runtime. Each program gave the output of the same program with no AOT code, and the programs used 284 AOT functions. A build with a changed layout record gave the same output with no AOT function. vmmap showed no page that is writable and executable in a program of `--aot`.
- The code of the 84 programs is 740,308 bytes, and the largest program uses 109,528 bytes of the 1,048,512 bytes of the region.
- The start time of the hello world of `docs/build.md`, the median of 200 runs: 3.63 ms without `--aot` and 3.61 ms with it.
- The Zig linker of arm64 macOS puts the section `__TEXT,__ztcl_aot` into `__TEXT,__text`. On x86-64 Linux the link of a runtime with the region failed in QA: the symbol `ztcl_aot_region` stayed undefined, because the x86 backend of Zig, which builds Debug code, does not emit global assembly. The ELF form is now the assembly file `src/jit/aotregion_elf.S`, which build.zig adds to the module. On 2026-11-30 a cross build on a Mac linked the runtime for x86-64 Linux in Debug and ReleaseSafe, and for arm64 Linux in Debug. In each one the region is in the segment that is read and execute (`r-x`), and the marker is in the file once. CI runs `tools/jit/aot-build.tcl` on x86-64 Linux with a Debug runtime, and it checks the map of the process (`/proc/PID/maps`).

## Acceptance of the phase

- `ztcl build --aot -o app main.tcl` on Linux x86-64 gives a binary that runs the corpus of `tests/jit/` with the same output as `ztcl`, and with no writable and executable page (`/proc/self/maps` of the process shows none).
- A runtime with a changed layout record runs the program with no AOT code and gives the same output.
- The start time of the hello world of `docs/build.md` with `--aot` is at most the start time without it.
- The size job reports the size of the regions and of the binary for each target.

## Rules

- No code of another AOT compiler. The design comes from the code generators of ztcl and the plan of [the static build](../static-build.md).
- Each task adds its numbers to the static build page: the size of the code of each instruction, the size of the regions, and the start time.
