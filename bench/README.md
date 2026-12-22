# Benchmarks

These are the programs that measure the speed of ztcl. The folder has the scripts and the recorded limits. The tools that run them and make the tables are in [tools/bench/](../tools/bench/README.md).

The scripts at the top are small, and each one tests one thing: `fib.tcl` tests calls, `strbuild.tcl` tests `append`, `lsort_int.tcl` tests a sort. For the speed of a whole program, look in `real/` and `compare/`.

## How it works

`tools/bench/bench.tcl` runs a script, such as `fib.tcl`, in ztcl and in one or more versions of tclsh. It compares the outputs first. When they are the same, it prints the best time of each. A fast wrong answer gives `differs` in place of a time.

Times change with the load of the machine. For small changes of the interpreter, `tools/bench/jit-perf.tcl` counts CPU instructions, and compares them with the `.tsv` files here. It needs `perf` on Linux.

## The folders

| Path | What it measures |
|---|---|
| `*.tcl` | One feature of the language each |
| `thread_*.tcl` | Threads, pools, and shared variables. They print their own times. |
| `bench.zig` | Point procs (`zig build bench`) |
| [real/](real/README.md) | Whole tasks, such as a Forth interpreter |
| [compare/](compare/README.md) | The same tasks in Tcl, Python, Go, and Zig: the published numbers |
| [gc/](gc/README.md) | The garbage collector |
| `size/` | Growing strings, lists, and dicts at large sizes |
| `stdlib/` | JSON, TLS, HTTP, SQLite, and templates, against other libraries |
| `text/` | `ztcl::text` against ICU |
| `tensor/` | Matrix products on the GPU and the CPU |
| `ideas/` | The scripts behind the performance ideas, with a counter of instructions |

| Data file | What it has |
|---|---|
| `jit-baseline.tsv` | The instruction counts with no JIT. A count can grow by at most 1 %. |
| `jit-gates.tsv`, `jit-gates2.tsv` | The most instructions with the first JIT tier, and with both tiers |
| `point-wasm.tsv` | The measured speed of point procs compiled to WebAssembly, against the native code |
| `stdlib/gates.tsv` | The least speed of the modules against other runtimes |

## What to watch out for

- Measure with a release build. A Debug build is many times slower.
- A script at the top must print the same text in each run. Tests use these files too: `jit-diff` and `wasm-aot` compare their output in different modes. Print results, and leave the times to the tool. Only the `thread_*.tcl` scripts print times.
- `jit-perf.tcl` skips a script that has no row in its `.tsv` file. A new script needs a new row to have a limit.
- Do not raise a limit to make a check pass. Find the slower code first.

## How to run it

```sh
zig build -Doptimize=ReleaseFast
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl --tclsh tclsh bench/fib.tcl
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/jit-perf.tcl --check off
zig-out/bin/ztcl --allow thread,event,package,clock bench/thread_pipe.tcl
```

With no script at the end, `bench.tcl` runs all the top scripts except the thread scripts.

## Read more

- [Performance](../docs/performance.md): the published results
- [Testing and benchmarks](../docs/dev/testing.md): how the numbers are measured
- [Performance ideas](../docs/dev/perf-ideas.md): the work that uses `ideas/`
