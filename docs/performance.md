# Performance

The numbers on this page come from [tclbench](https://github.com/tcltk/tclbench), the benchmark suite of the Tcl core. It has 36 files of benchmarks for strings, lists, dicts, expressions, procs, regular expressions, files, and more. `tools/tclbench.tcl` runs each benchmark in ztcl and in tclsh 8.6.16, 9.0.5, and 9.1.0, and keeps the result of each one. A benchmark gets a time only when ztcl gives the same result as tclsh 9.1.0. The page lists the other benchmarks by name.

Each ratio is the time of tclsh divided by the time of ztcl. Above 1, ztcl is faster. A ratio for many benchmarks is the geometric mean of their ratios.

## The machines

| Machine | Same result | Against 8.6.16 | Against 9.0.5 | Against 9.1.0 |
|---|---:|---:|---:|---:|
| Raspberry Pi 5, Linux, arm64 | In progress | | | |
| Intel Core i7-6700K, Linux, x86-64 | To come | | | |
| Apple silicon, macOS, arm64 | To come | | | |
| Windows, x86-64 | To come | | | |

The run on the Raspberry Pi 5 is in progress. The other machines get a section of their own when their runs are done.

## Run it

The tool builds each tclsh from the source of its release with the same options on each machine, and runs ztcl as `tclsh9.1`, so ztcl has the capabilities of tclsh. Build ztcl with `-Doptimize=ReleaseFast`. ztcl runs in its default mode, with the JIT.

```sh
zig build -Doptimize=ReleaseFast
ln -sf ztcl zig-out/bin/tclsh
zig-out/bin/tclsh tools/tclbench.tcl build --prefix ~/opt
zig-out/bin/tclsh tools/tclbench.tcl run --ztcl zig-out/bin/ztcl \
    --tclsh 8.6.16=$HOME/opt/tcl-8.6.16/bin/tclsh8.6 \
    --tclsh 9.0.5=$HOME/opt/tcl-9.0.5/bin/tclsh9.0 \
    --tclsh 9.1.0=$HOME/opt/tcl-9.1.0/bin/tclsh9.1 \
    --work tclbench-work > section.md
```

`build` gets each release at its `core-` tag from https://github.com/tcltk/tcl and runs `./configure --disable-shared`, `make`, and `make install` in `unix/`. On Windows, build each release in `win/` with `nmake -f makefile.vc release` and `nmake -f makefile.vc install INSTALLDIR=DIR`. `run` uses the iterations of tclbench's `runbench.tcl`: 5,000, with fewer for a slow benchmark. It prints the section of this page for the machine. `report --work tclbench-work` prints it again from the data of the run.

Each time is in microseconds for one iteration of the benchmark, as `libbench.tcl` gives it.

## Raspberry Pi 5, Linux, arm64

In progress.

## Intel Core i7-6700K, Linux, x86-64

To come.

## Apple silicon, macOS, arm64

To come.

## Windows, x86-64

To come.
