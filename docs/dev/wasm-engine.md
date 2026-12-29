# The wasm engine of ztcl (#202)

ztcl is a WebAssembly host: `ztcl::wasm` decodes, validates, and runs wasm modules in the limits of the interpreter. The engine is our own code in Zig, written from the WebAssembly core specification 2.0, the WASI preview 1 documents, and the spec test suite (as data). No other engine is linked or read. wasmtime is a test tool only: it runs the same programs for the output and the speed numbers.

## Files

| File | What it has |
|---|---|
| `src/wasmrt/module.zig` | The decoder and the validator of the binary format. The same pass writes the internal code of each function. |
| `src/wasmrt/exec.zig` | The store, the instantiation, and the interpreter. |
| `src/wasmrt/wasi.zig` | The WASI preview 1 imports, on the capabilities of ztcl. |
| `src/wasmrt/cmd.zig` | The command `ztcl::wasm` (module `ztcl::wasm`, flag `-Dmod-wasmrt`). |
| `src/wasmrt/component.zig` | The decoder of components, and the check of their types. |
| `src/wasmrt/component_cmd.zig` | The part of `ztcl::wasm` for components: the links and the calls. |
| `src/wasmrt/component_wit.zig` | The check of a component against a world of a WIT text. |
| `src/wasmrt/wit.zig` | The lexer and the parser of WIT, which `tools/wasm/witgen/` uses too. |
| `src/wasmrt/spec_runner.zig` | The runner of the spec tests: `zig build wasm-spec -- FILE.json...`. |
| `tests/wasm/` | WASI programs in C, Zig, and Go, and `run.sh`, which builds them and compares the output of ztcl with wasmtime. |

The module is in the native builds only: `src/modules.zig` leaves it out of each wasm target, so `ztcl.wasm` does not grow.

## Engine tiers

1. The interpreter. The internal code is an array of instructions of 16 bytes: an opcode, a 32-bit immediate, and a 64-bit immediate. A branch has the index of its target and the height and the arity of its label, so a branch moves its values with no search. `block`, `loop`, and `end` give no instruction. The values of all frames are on one stack of 64-bit slots, and a call of a wasm function puts no frame on the native stack.
2. The JIT tier: `src/wasmrt/jit.zig` picks the backend of the target, `jit_x64.zig` (x86-64 System V, on Linux and Windows) or `jit_a64.zig` (arm64 AAPCS64, on macOS and Linux), and `jit_rt.zig` has the runtime they share: the context, the trap codes, the helpers, the region, and `run`. See [The JIT](#the-jit).
3. Later: an optimizing tier for hot functions, when the numbers of the baseline call for it. A function is hot after a count of calls and loop passes. The tier keeps the compute units and the traps of the interpreter exactly, and `docs/dev/jit-review.md` is its review.

## The JIT

The compiler reads the internal code of a module once and writes one buffer of machine code for all its functions into the executable region of `src/jit/mem.zig` (W^X). It keeps the frame layout of the interpreter: `module.zig` records the height of the stack before each instruction, so the JIT addresses the same slots. On x86-64 it is one pass with a cache of registers ([speed-wasm-engine.md](speed-wasm-engine.md)):

- The hot locals of each function live in registers: the integer locals in rbp, r15, rsi, rdi, and r8 to r10, the float locals in xmm8 to xmm15. A weight of 8 for each loop level picks them. A function with fewer locals gives the free registers to the scratch pool.
- Each operand of the value stack is a slot, a register, a constant, or a local. The JIT writes the operands to their slots only at a label, a branch, a helper, or a call.
- A compare and its `br_if`, `if`, or `select` become one `cmp` and a `jcc` or a `cmov`. The JIT keeps a compare and its jump inside 32 bytes and starts each loop on 32 bytes (the jump erratum of Skylake).
- A bounds check of a local register stays valid until the next label or the next write of the local. A constant address has one check for each block.
- The compute units are in r14. The depth check compares the stack pointer with one limit.
- Each `call_indirect` of table 0 has an inline cache in the instance: the element of the table and the code of its function.
- The integer, float, conversion, memory, local, global, select, and branch instructions are inline. Each other instruction calls `exec.simple`, the same code that the interpreter inlines, so the two tiers give the same values and NaN bits. Traps restore the native stack of the entry and return a code.
- The SIMD instructions are inline too (`jit_x64_simd.zig`, `jit_a64_simd.zig`, below).

### SIMD

A `v128` is two slots of the frame, and one vector register in the cache: an entry of the cache with the flag `wide` holds the register, and the entry of the second slot is empty. The hot `v128` locals live in the float registers of the locals. The constants of a function go in a pool after its code: x86-64 reads them with a RIP-relative operand, arm64 with `adr` and `ldr q`.

- x86-64 uses SSE up to SSE4.2 (`pcmpgtq` for `i64x2.gt_s`). The JIT checks the bits of CPUID leaf 1 for SSSE3, SSE4.1, and SSE4.2; without them a module with SIMD runs in the interpreter.
- arm64 uses NEON, which each arm64 CPU has. A shuffle is a `tbl` of two registers (v30 and v31).
- `f32x4.min` and its group give the canonical NaN for a NaN operand, as the interpreter does: a compare of each operand with itself makes the mask of the NaN lanes. `ceil`, `floor`, `trunc`, and `nearest` give the quiet NaN of their operand on both tiers.
- The interpreter gives each relaxed instruction a fixed result. The JIT compiles a relaxed instruction inline when its result is the result of the strict form (`relaxed_swizzle`, `relaxed_trunc`, `relaxed_laneselect`, `relaxed_min`, `relaxed_max`, `relaxed_q15mulr`).
- These instructions call `exec.simple`: the variable shifts of `i8x16` on x86-64, `relaxed_madd`, `relaxed_nmadd`, the relaxed dot products, and `global.get` and `global.set` of a `v128`.

Checks: the 58 SIMD files of the spec set (25,477 commands) and the full set (53,180 pass, 32 fail, the same failures with `-nojit`), with and without `-guard`, on x86-64 and on a Pi 5. `wasm-fuzz -simd 1` adds a `v128` local and the SIMD instructions to the random functions: seeds 1 to 3 and 11 to 25 give 0 differences on x86-64, and seeds 1 to 3 give 0 on the Pi, with and without `-guard`. With `paddd` changed to `psubd` on purpose, 47 spec commands fail and the fuzzer finds 8 differences.


The limits stay exact: one compute unit at the entry of a function (the interpreter counts it at the call) and one at each loop start, the same depth of 20,000 frames checked at the same point, and an explicit bounds check before each access of memory. Two cases nest runs of the store and can differ from the interpreter at their limits: a recursion through another instance or a host function (100 nested runs), and the native stack of nested runs, which share one limit of 1 MiB.

Checks: the spec suite of 2.0 runs with and without the JIT (27,412 commands, 0 failures each). `zig build wasm-fuzz` writes random valid modules (integer and float arithmetic, traps, loops, loads and stores at the end of memory, `memory.grow`, calls) and compares the results, the traps, the compute units left, and the bytes of memory: seeds 1 to 5 gave 52,024 calls, 19,511 traps, and 0 differences. The WASI programs and the C packages run with the JIT.

Numbers on 2026-11-27, x86-64 Linux under a load average of 16 (medians of 3 runs, whole process):

| Program | Native | wasmtime (Cranelift) | wasmtime (Winch) | ztcl interpreter | ztcl JIT |
|---|---:|---:|---:|---:|---:|
| fib(35) and a sieve of 2,000,000 (C) | 0.057 s | 0.094 s | 0.186 s | 3.811 s | 0.420 s |
| SQLite package: 20,000 inserts in one transaction | | | | 2,173 ms | 234 ms |

The JIT is 9 times faster than the interpreter and 2.3 times the time of the Winch baseline (before the cache of registers). [speed-wasm-engine.md](speed-wasm-engine.md) has the times after it. Guard pages and SIMD came after.

### arm64

`jit_a64.zig` has the design of the x86-64 backend on the shared cache of registers (`jit_cache.zig`), with the encoders of `src/jit/a64.zig`: x19 holds the context, x20 the frame, x21 its offset, x22 and x23 the base and the length of memory 0, x24 the compute units; the locals live in x25 to x28, x12 to x15, and d8 to d15; a wasm call is a `bl` with a frame of 32 bytes. Each function has its own trap stubs. The region of `src/jit/mem.zig` gives `MAP_JIT` with the write switch of each thread and the flush of the instruction cache on macOS, and W^X pages with the flush on Linux, and the code goes straight into it. iOS forbids code made at run time, so it interprets. [speed-wasm-engine.md](speed-wasm-engine.md) has the times on a Raspberry Pi 5.

Checks of the first arm64 JIT on macOS (2026-11-30): the spec suite of 2.0 with and without the JIT, 27,412 commands and 0 failures each; `wasm-fuzz -seed 1 -count 300`, 8,176 calls and 0 differences, and with an `i32.add` changed on purpose the fuzzer fails; the WASI programs. The CI job of arm64 Linux runs the same steps. Times of a ReleaseFast runner, the best of 3 runs of `ztcl::wasm run` (C at `-O2`):

| Program | Interpreter | JIT | Ratio |
|---|---:|---:|---:|
| fib(30) | 97.0 ms | 15.1 ms | 6.4 |
| a sieve of 2,000,000, 5 times | 1,087.8 ms | 150.5 ms | 7.2 |
| xorshift and FNV-1a hash, 30,000,000 rounds | 2,149.8 ms | 425.1 ms | 5.1 |

## Memory model

A linear memory is one block of the counting allocator of the interpreter, with a bounds check on each access. `memory.grow` copies the block, and it gives -1 when the new size is above the memory limit of the interpreter.

Guard pages (`src/wasmrt/guard.zig`) are an option of the process. The embedder turns them on with `ztcl_wasm_guard_pages()` (`ztcl.wasmGuardPages` in Zig), and the `ztcl` program turns them on at its start. The library alone installs no signal handler. With guard pages on, a memory of 32-bit addresses and pages of 64 KiB is the start of a reservation of 8 GiB. Only the pages of its size can be read and written, and `memory.grow` opens more pages in place, with no copy. The memory count charges the bytes of the size, as for an allocation, so the count is the same with guard pages on and off.

The JIT code for such a memory has no bounds check on a load. An address is a 32-bit index plus an offset below 2 GiB, so each access stays inside the reservation, and an access past the size faults. The handler of SIGSEGV and SIGBUS checks that the program counter is in the region of the wasm JIT and that the fault address is in the reservation of the memory of the run. It then sends the machine code to its trap exit with the trap code of an out of bounds access. It sends each other fault to the handler that was there before. A store on x86-64 has no check either: x86-64 writes no byte of a store that faults. A store of more than one byte on arm64 keeps its check, because arm64 can write the bytes of a store before the end of the memory when the rest faults, and the interpreter writes none.

The code of a module records whether it has bounds checks. Code without them runs only on an instance whose memory has guard pages: a memory made before the call, or a reservation that the system refuses, runs in the interpreter. Guard pages exist on Linux on x86-64 and arm64, and on arm64 macOS.

## Limits

- Compute: one unit for each call (wasm, host, or WASI) and each pass of a loop, one unit for each 64 instructions with no other unit between them, and one unit for each 4,096 bytes of a bulk instruction. These are the same units as the units of Tcl code, so a C loop stops at the compute limit. The decoder counts the instructions since the last unit on each way to a place, jumps too (`Compiler.work` of `module.zig`), and puts a `tick` instruction there, so the interpreter and each JIT count the same. A short loop has the one `tick` at its start. `call -limit` caps one call.
- Memory: the modules, the memories, the tables, and the value stack are in the counting allocator.
- Stack: 20,000 frames and 1,048,576 slots, then the trap `call stack exhausted`. A host call into Tcl and back into wasm nests at most 100 times.

## The WASI host

Each function of preview 1 has a host function. [The module page](../modules/wasm.md#wasi) lists the mapping on the capabilities. Files go through `fsroot.zig`, so the jail and host mode work as for `open`. The clock goes through `tape.zig`, so a recorded replay (#178) gives the same values. Standard output goes through `puts`.

WASI 0.2 and 0.3 (the component model) come after the JIT tier. The canonical ABI of `src/wasi/` (the guest side) is the model for the host side.

## The module ABI for C packages (04e)

`docs/dev/cext-tasks/04e-wasm-engine.md` has the plan: a C package built for `wasm32-wasi` with `libztclstubs.a` imports the functions of the module `ztcl` (`cmd_create`, `cmd_delete`, `eval`, `pkg_provide`, `err_get`, `err_set`, and `call`, the typed call of `zside.Op` for variables and the interp tree) and exports `ztcl_cext_dispatch`. In native ztcl, these imports are host functions of `cmd.zig`, and `load FILE.wasm` instantiates the package with them and with WASI.

## State

| Step | State |
|---|---|
| 1. Decoder and validator | Done. All binary tests of the spec suite of 2.0 pass. |
| 2. Interpreter | Done: the instructions of 2.0 with no SIMD. The spec suite of 2.0 (tag `wg-2.0` of WebAssembly/spec): 27,412 commands pass, 0 fail; 585 text-format commands are skipped. |
| 3. Tcl API and the module page | Done: `ztcl::wasm`, `docs/modules/wasm.md`. |
| 4. WASI preview 1 | Done: programs of C (`zig cc`), Zig, and TinyGo run with the same output as wasmtime. Rust: no `wasm32-wasip1` target in the local toolchain. |
| 5. C packages | Done: `ztcl::wasm package FILE ?prefix?` (`src/wasmrt/cext.zig`). The 12 test packages of `tests/cext` that `tools/cext/wasm-check.tcl` runs give the output of tclsh (`tools/cext/engine-check.tcl`). The SQLite package of the spike loads and runs: 20,000 inserts in one transaction took 2,397 ms with the interpreter. Next: `load FILE.wasm` in the `package` capability calls the same code. |
| 6. JIT tier | The baseline JIT on x86-64 Linux and Windows and on arm64 macOS and Linux, on by default, with guard pages and SIMD. |
| 7. Component model | Components with numbers: `ztcl::wasm component` ([wasm-component.md](wasm-component.md)). WASI 0.3 is later. |

## Spec tests

```sh
git clone --depth 1 --branch wg-2.0 --filter=blob:none --sparse https://github.com/WebAssembly/spec.git
cd spec && git sparse-checkout set test/core
for f in test/core/*.wast; do n=$(basename $f .wast); mkdir -p json/$n
  wasm-tools json-from-wast $f -o json/$n/$n.json --wasm-dir json/$n; done
zig build wasm-spec -- json/*/*.json
```

The rule of 2.0 for `global.get` in a constant expression is in force: only an imported global. A later release of the specification lets it read any earlier immutable global.

## Open questions

- NaN bits: the float instructions use the instructions of the host, so the bits of a NaN result can differ between x86-64 and arm64. The specification allows this. A script that needs the same bits on each host can be told to canonicalize; the default is no canonicalization.
- The code of a deleted module with instances stays until the end of the interpreter, because a table of another instance can hold its functions.
