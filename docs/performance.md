# Performance

The numbers on this page come from [Are We Fast Yet](#are-we-fast-yet) and from [tclbench](https://github.com/tcltk/tclbench), the benchmark suite of the Tcl core. It has 36 files of benchmarks for strings, lists, dicts, expressions, procs, regular expressions, files, and more. `tools/bench/tclbench.tcl` runs each benchmark in ztcl and in tclsh 8.6.16, 9.0.5, and 9.1.0, and keeps the result of each one. A benchmark gets a time only when ztcl gives the same result as tclsh 9.1.0. The page lists the other benchmarks by name.

Each ratio is the time of tclsh divided by the time of ztcl. Above 1, ztcl is faster. A ratio for many benchmarks is the geometric mean of their ratios.

## Are We Fast Yet

[Are We Fast Yet](https://github.com/smarr/are-we-fast-yet) is a set of 14 programs that compare languages on the same work: objects, closures, lists, and loops. `bench/compare/tcl/` has the Tcl versions. ztcl 1.0.0-beta.22 runs each program faster than tclsh 8.6.16 in instructions, and 13 of the 14 faster in time. Over the 14 programs, tclsh runs 2.09 times the instructions of ztcl, and ztcl is 1.91 times as fast. The suite is the work of Marr, Daloze, and Mössenböck (DLS 2016): see [the reference](references/awfy.md).

| Program | Args | Instructions | Time | tclsh ms | ztcl ms |
|---|---|---:|---:|---:|---:|
| richards | 4 | 1.51 | 1.25 | 1593 | 1278 |
| deltablue | 3 1000 | 1.61 | 1.37 | 974 | 710 |
| json | 20 | 1.34 | 1.21 | 954 | 791 |
| havlak | 1 1 0 3 | 1.02 | 0.81 | 58 | 72 |
| cd | 1 10 | 1.65 | 1.19 | 253 | 212 |
| list | 1500 | 1.78 | 1.74 | 3612 | 2076 |
| bounce | 1500 | 2.74 | 2.81 | 6020 | 2145 |
| mandelbrot | 500 | 2.58 | 2.56 | 2800 | 1095 |
| nbody | 250000 | 1.96 | 2.00 | 4765 | 2378 |
| permute | 1000 | 3.16 | 3.13 | 6111 | 1952 |
| queens | 1000 | 3.42 | 3.65 | 5843 | 1603 |
| sieve | 1000 | 3.51 | 3.40 | 1381 | 406 |
| storage | 1000 | 3.17 | 2.60 | 3962 | 1523 |
| towers | 300 | 1.88 | 1.74 | 3298 | 1898 |
| Geometric mean | | 2.09 | 1.91 | | |

The columns Instructions and Time are the count of tclsh divided by the count of ztcl, so above 1, ztcl is faster. Instructions are the user-space instructions of `perf stat -e instructions:u`, the median of 5 runs. Times are wall-clock milliseconds, the best of 3 runs. The output of each program equals the output of tclsh 8.6.16. havlak runs in fewer instructions but in more time. Its run is short: 58 ms in tclsh.

Intel Core i7-6700K at 4.00 GHz, Linux 7.3.6, x86-64. ztcl 1.0.0-beta.22 (commit 0ef9be42) built with `zig build -Doptimize=ReleaseFast`, tclsh 8.6.16. 2026-12-16.

## The machines

| Machine | Same result | Against 8.6.16 | Against 9.0.5 | Against 9.1.0 |
|---|---:|---:|---:|---:|
| Raspberry Pi 5, Linux, arm64 | 474 of 516 | 1.26 | 1.28 | 1.33 |
| Intel Core i7-6700K, Linux, x86-64 | To come | | | |
| Apple M1, macOS, arm64 | 479 of 516 | 1.49 | 1.53 | 1.56 |
| Windows, x86-64 | To come | | | |

The Raspberry Pi 5 and the Apple M1 have numbers now. The other machines get a section of their own when their runs are done.

## Run it

The tool builds each tclsh from the source of its release with the same options on each machine, and runs ztcl as `tclsh9.1`, so ztcl has the capabilities of tclsh. Build ztcl with `-Doptimize=ReleaseFast`. ztcl runs in its default mode, with the JIT.

```sh
zig build -Doptimize=ReleaseFast
ln -sf ztcl zig-out/bin/tclsh
zig-out/bin/tclsh tools/bench/tclbench.tcl build --prefix ~/opt
zig-out/bin/tclsh tools/bench/tclbench.tcl run --ztcl zig-out/bin/ztcl \
    --tclsh 8.6.16=$HOME/opt/tcl-8.6.16/bin/tclsh8.6 \
    --tclsh 9.0.5=$HOME/opt/tcl-9.0.5/bin/tclsh9.0 \
    --tclsh 9.1.0=$HOME/opt/tcl-9.1.0/bin/tclsh9.1 \
    --work tclbench-work > section.md
```

`build` gets each release at its `core-` tag from https://github.com/tcltk/tcl and runs `./configure --disable-shared`, `make`, and `make install` in `unix/`. On Windows, build each release in `win/` with `nmake -f makefile.vc release` and `nmake -f makefile.vc install INSTALLDIR=DIR`. `run` uses the iterations of tclbench's `runbench.tcl`: 5,000, with fewer for a slow benchmark. It prints the section of this page for the machine. `report --work tclbench-work` prints it again from the data of the run.

Each time is in microseconds for one iteration of the benchmark, as `libbench.tcl` gives it.

Some benchmarks give a result that changes from one interpreter to another, so they never match: the benchmarks with `rand` (ztcl#1630), `FILE glob tmpdir`, whose result has the process ID in its paths, and `MATRIX transposition-0`, whose result has the order of `array names`. The others with another result or an error are open issues: ztcl#1640 (`fcopy` to `shiftjis`) and ztcl#1642 (`lsearch -sorted`).

## Raspberry Pi 5, Linux, arm64

Raspberry Pi 5 Model B Rev 1.1, Linux 6.18.65+rpt-rpi-2712 aarch64. ztcl 1.0.0-beta.10 (9.1.0) aarch64-linux-gnu fast, tclsh 8.6.16, tclsh 9.0.5, tclsh 9.1.0. tclbench dda1bacf, 2026-12-05.

Of the 516 benchmarks that tclsh 9.1.0 runs with no error and times, ztcl gives the same result in 474, another result in 41, and an error or no time in 1. 3 more give an error or no time in tclsh 9.1.0.

Each number is the time of tclsh divided by the time of ztcl: above 1, ztcl is faster. It is the geometric mean over the benchmarks with the same result.

| File | Benchmarks | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---:|---:|---:|---:|
| **All** | 474 | 1.26 | 1.28 | 1.33 |
| array | 3 | 2.95 | 3.24 | 3.25 |
| catch | 5 | 3.07 | 3.36 | 3.39 |
| conditional | 20 | 2.02 | 2.02 | 2.16 |
| data | 4 | 2.09 | 2.52 | 2.50 |
| eval | 7 | 3.71 | 3.70 | 3.71 |
| expr | 33 | 2.02 | 2.06 | 2.08 |
| fcopy | 1 | 0.10 | 1.04 | 0.47 |
| file | 24 | 1.25 | 1.79 | 1.74 |
| format | 1 | 4.12 | 4.36 | 4.40 |
| heapsort | 6 | 1.00 | 1.14 | 1.13 |
| klist | 9 | 1.90 | 1.84 | 1.85 |
| list | 70 | 0.78 | 0.77 | 0.75 |
| loops | 7 | 3.98 | 4.18 | 4.36 |
| map | 25 | 1.27 | 1.27 | 1.48 |
| matrix | 4 | 2.05 | 2.23 | 2.11 |
| methods | 11 | 2.16 | 2.14 | 2.15 |
| namespace | 1 | 1.65 | 1.61 | 1.61 |
| proc | 14 | 1.69 | 1.63 | 1.63 |
| read | 32 | 1.52 | 1.75 | 1.40 |
| regexp | 55 | 0.94 | 0.97 | 0.93 |
| split | 13 | 1.12 | 1.26 | 1.29 |
| string | 103 | 0.96 | 0.84 | 1.05 |
| unset | 7 | 2.40 | 2.36 | 2.38 |
| vars | 16 | 1.61 | 1.64 | 1.65 |
| wordcount | 3 | 2.75 | 2.89 | 2.79 |

Another result: `EXPR rand range`, `FILE glob  tmpdir (60 entries)`, `KLIST shuffle0 llength 10`, `KLIST shuffle0 llength 100`, `KLIST shuffle0 llength 1000`, `KLIST shuffle0 llength 10000`, `KLIST shuffle1-s llength 10`, `KLIST shuffle1-s llength 100`, `KLIST shuffle1-s llength 1000`, `KLIST shuffle1a llength 10`, `KLIST shuffle1a llength 100`, `KLIST shuffle1a llength 1000`, `KLIST shuffle1a llength 10000`, `KLIST shuffle2 llength 10`, `KLIST shuffle2 llength 100`, `KLIST shuffle2 llength 1000`, `KLIST shuffle2 llength 10000`, `KLIST shuffle3 llength 10`, `KLIST shuffle3 llength 100`, `KLIST shuffle3 llength 1000`, `KLIST shuffle3 llength 10000`, `KLIST shuffle4 llength 10`, `KLIST shuffle4 llength 100`, `KLIST shuffle4 llength 1000`, `KLIST shuffle4 llength 10000`, `KLIST shuffle5-s llength 10`, `KLIST shuffle5-s llength 100`, `KLIST shuffle5-s llength 1000`, `KLIST shuffle5a llength 10`, `KLIST shuffle5a llength 100`, `KLIST shuffle5a llength 1000`, `KLIST shuffle5a llength 10000`, `KLIST shuffle6 llength 10`, `KLIST shuffle6 llength 100`, `KLIST shuffle6 llength 1000`, `KLIST shuffle6 llength 10000`, `LIST sorted search, middle item`, `MATRIX transposition-0`, `SPLIT, rand 100 c`, `SPLIT, rand 1000 c`, `SPLIT, rand 10000 c`.

An error or no time in ztcl: `FCOPY encoding: 160K`.

An error or no time in tclsh 9.1.0: `FCOPY binary: 160K`, `MAP http mapReply`, `TRACE no trace set`.

<details><summary>The time of each benchmark</summary>

Microseconds for each iteration. Lower is faster.

| Benchmark | ztcl | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---:|---:|---:|---:|
| `ARRAY format genKeys 50` | 15.80 | 44.11 | 43.65 | 43.82 |
| `ARRAY format genKeys 500` | 192.28 | 423.9 | 420.49 | 425.34 |
| `ARRAY makeHash 500 50` | 5385.96 | 22429.7 | 30289.24 | 30133.68 |
| `CATCH error, complex` | 0.79 | 3.23 | 3.88 | 3.86 |
| `CATCH no catch used` | 0.35 | 1.01 | 1.04 | 1.06 |
| `CATCH return error` | 0.78 | 3.2 | 3.89 | 3.8 |
| `CATCH return except` | 0.45 | 1.07 | 1.1 | 1.13 |
| `CATCH return ok` | 0.45 | 1.07 | 1.1 | 1.12 |
| `DATA access in a list` | 13.29 | 37.51 | 45.37 | 42.43 |
| `DATA access in an array` | 65.93 | 70.64 | 92.32 | 95.98 |
| `DATA create in a list` | 12.62 | 52.66 | 59.32 | 60.43 |
| `DATA create in an array` | 79.73 | 121.34 | 142.08 | 140.77 |
| `EVAL cmd and mixed lists` | 36.12 | 407.51 | 422.62 | 420.28 |
| `EVAL cmd eval as list` | 0.30 | 0.74 | 0.73 | 0.74 |
| `EVAL cmd eval as string` | 0.50 | 2.87 | 2.99 | 2.92 |
| `EVAL cmd eval in list obj var` | 0.54 | 1.4 | 1.37 | 1.38 |
| `EVAL cmd eval in list obj {*}` | 0.73 | 1.16 | 1.12 | 1.13 |
| `EVAL list cmd and mixed lists` | 13.05 | 409.07 | 423.21 | 421.06 |
| `EVAL list cmd and pure lists` | 13.24 | 6.23 | 5.9 | 6.0 |
| `EXPR $a != $b dbl` | 0.33 | 0.52 | 0.52 | 0.52 |
| `EXPR $a != $b int` | 0.16 | 0.48 | 0.48 | 0.48 |
| `EXPR $a != $b str (!= len)` | 1.36 | 0.79 | 0.82 | 0.82 |
| `EXPR $a != $b str (== len)` | 1.03 | 0.79 | 0.82 | 0.82 |
| `EXPR $a == $b dbl` | 0.44 | 0.52 | 0.52 | 0.52 |
| `EXPR $a == $b int` | 0.16 | 0.48 | 0.48 | 0.48 |
| `EXPR $a == $b str (!= len)` | 1.27 | 0.8 | 0.82 | 0.82 |
| `EXPR $a == $b str (== len)` | 1.02 | 0.81 | 0.84 | 0.82 |
| `EXPR abs as expr` | 0.23 | 0.43 | 0.42 | 0.43 |
| `EXPR abs builtin` | 0.21 | 0.53 | 0.51 | 0.52 |
| `EXPR braced` | 0.48 | 1.36 | 1.31 | 1.32 |
| `EXPR builtin dyn` | 1.91 | 3.69 | 3.9 | 4.25 |
| `EXPR builtin sin` | 0.20 | 0.63 | 0.6 | 0.6 |
| `EXPR cast double` | 0.19 | 0.62 | 0.59 | 0.61 |
| `EXPR cast int` | 0.19 | 0.69 | 0.61 | 0.61 |
| `EXPR fifty operands` | 0.28 | 1.25 | 1.19 | 1.22 |
| `EXPR incr with expr` | 0.10 | 0.36 | 0.34 | 0.35 |
| `EXPR incr with incr` | 0.10 | 0.34 | 0.33 | 0.33 |
| `EXPR inline` | 0.35 | 1.26 | 1.27 | 1.27 |
| `EXPR one operand` | 0.10 | 0.35 | 0.34 | 0.34 |
| `EXPR rand range func` | 0.37 | 1.23 | 1.13 | 1.14 |
| `EXPR ten operands` | 0.13 | 0.52 | 0.5 | 0.51 |
| `EXPR unbraced` | 4.14 | 7.34 | 8.06 | 8.71 |
| `EXPR unbraced long` | 22.92 | 22.57 | 26.51 | 26.99 |
| `EXPR UpdStrOfDbl+1.23 prec0` | 0.49 | 0.68 | 0.73 | 0.74 |
| `EXPR UpdStrOfDbl+1.23 prec12` | 0.50 | 0.76 | 0.74 | 0.74 |
| `EXPR UpdStrOfDbl+1.23 prec17` | 0.50 | 0.76 | 0.74 | 0.74 |
| `EXPR UpdStrOfDbl+1e-4 prec0` | 0.49 | 0.93 | 0.98 | 0.99 |
| `EXPR UpdStrOfDbl+1e-4 prec12` | 0.51 | 0.77 | 0.98 | 1.0 |
| `EXPR UpdStrOfDbl+1e-4 prec17` | 0.53 | 0.99 | 0.98 | 0.99 |
| `EXPR UpdStrOfDbl+1e27 prec0` | 0.50 | 1.43 | 1.4 | 1.39 |
| `EXPR UpdStrOfDbl+1e27 prec12` | 0.52 | 0.76 | 1.4 | 1.39 |
| `EXPR UpdStrOfDbl+1e27 prec17` | 0.51 | 1.58 | 1.4 | 1.39 |
| `FCOPY std: 160K` | 889.34 | 93.06 | 923.75 | 419.4 |
| `FILE exec interp` | 1480.63 | 2084.09 | 7219.73 | 6556.13 |
| `FILE exec interp: pkg require` | 1832.96 | 5934.7 | 11498.7 | 10894.1 |
| `FILE exists tmpfile (obj)` | 1.94 | 1.38 | 1.57 | 1.53 |
| `FILE exists ~` | 2.30 | 0.78 | 1.18 | 1.28 |
| `FILE exists! tmpfile (obj)` | 1.92 | 1.37 | 1.52 | 1.49 |
| `FILE exists! tmpfile (str)` | 2.14 | 2.01 | 2.61 | 2.57 |
| `FILE glob / all subcommands` | 2126.62 | 2516.85 | 3014.4 | 3164.2 |
| `FILE glob / atime` | 117.24 | 160.09 | 241.93 | 238.24 |
| `FILE glob / attributes` | 722.90 | 1343.39 | 1443.07 | 1428.84 |
| `FILE glob / dirname` | 27.43 | 54.77 | 60.71 | 59.7 |
| `FILE glob / executable` | 117.41 | 153.46 | 229.56 | 225.24 |
| `FILE glob / exists` | 117.92 | 151.7 | 226.73 | 223.26 |
| `FILE glob / extension` | 28.23 | 58.64 | 76.63 | 63.28 |
| `FILE glob / isdirectory` | 118.43 | 158.9 | 262.06 | 237.29 |
| `FILE glob / isfile` | 119.48 | 158.99 | 243.24 | 237.51 |
| `FILE glob / mtime` | 123.52 | 160.24 | 242.54 | 237.82 |
| `FILE glob / owned` | 123.58 | 168.64 | 284.23 | 274.82 |
| `FILE glob / readable` | 122.88 | 150.96 | 228.14 | 223.4 |
| `FILE glob / rootname` | 33.14 | 64.85 | 70.53 | 68.64 |
| `FILE glob / size` | 129.31 | 158.83 | 242.44 | 236.61 |
| `FILE glob / tail` | 40.93 | 54.64 | 60.49 | 59.4 |
| `FILE glob / writable` | 128.23 | 153.59 | 232.13 | 224.96 |
| `FILE recurse / -dir` | 768.23 | 709.75 | 925.83 | 915.84 |
| `FILE recurse / cd` | 851.93 | 883.18 | 1196.96 | 1196.54 |
| `FORMAT gen` | 0.22 | 0.91 | 0.96 | 0.97 |
| `HEAPSORT size 10` | 17.64 | 20.03 | 21.75 | 22.22 |
| `HEAPSORT size 50` | 174.48 | 173.33 | 191.08 | 195.07 |
| `HEAPSORT size 100` | 420.29 | 422.28 | 464.71 | 477.95 |
| `HEAPSORT2 size 10` | 8.29 | 15.29 | 17.93 | 17.23 |
| `HEAPSORT2 size 50` | 130.04 | 127.65 | 152.62 | 145.09 |
| `HEAPSORT2 size 100` | 620.18 | 302.34 | 361.15 | 345.52 |
| `IF 1/0 check` | 0.12 | 0.38 | 0.37 | 0.39 |
| `IF else true al` | 1.23 | 0.8 | 0.82 | 0.9 |
| `IF else true numeric` | 0.14 | 0.53 | 0.54 | 0.58 |
| `IF elseif true al` | 1.21 | 0.79 | 0.77 | 0.84 |
| `IF elseif true numeric` | 0.14 | 0.56 | 0.57 | 0.62 |
| `IF if false al/al` | 0.89 | 0.62 | 0.61 | 0.66 |
| `IF if false al/num` | 0.75 | 0.62 | 0.61 | 0.67 |
| `IF if false num/num` | 0.14 | 0.47 | 0.46 | 0.5 |
| `IF if true al` | 0.67 | 0.56 | 0.56 | 0.6 |
| `IF if true al/al` | 0.91 | 0.59 | 0.57 | 0.61 |
| `IF if true num/num` | 0.14 | 0.5 | 0.49 | 0.53 |
| `IF if true numeric` | 0.13 | 0.48 | 0.49 | 0.51 |
| `IF multi 1st true` | 0.13 | 0.49 | 0.49 | 0.52 |
| `IF multi 2nd true` | 0.13 | 0.54 | 0.55 | 0.6 |
| `IF multi 9th true` | 0.16 | 0.86 | 0.91 | 0.99 |
| `IF multi default true` | 0.16 | 0.85 | 0.9 | 0.98 |
| `KLIST shuffle0 llength 1` | 1.66 | 2.27 | 2.5 | 2.51 |
| `KLIST shuffle1-s llength 1` | 0.76 | 1.66 | 1.5 | 1.5 |
| `KLIST shuffle1a llength 1` | 0.92 | 2.11 | 1.96 | 1.97 |
| `KLIST shuffle2 llength 1` | 1.48 | 1.9 | 1.94 | 1.96 |
| `KLIST shuffle3 llength 1` | 0.93 | 1.73 | 1.64 | 1.64 |
| `KLIST shuffle4 llength 1` | 1.02 | 1.76 | 1.73 | 1.72 |
| `KLIST shuffle5-s llength 1` | 0.61 | 1.37 | 1.25 | 1.26 |
| `KLIST shuffle5a llength 1` | 0.76 | 1.64 | 1.53 | 1.55 |
| `KLIST shuffle6 llength 1` | 0.19 | 0.45 | 0.45 | 0.46 |
| `LIST append to list` | 0.28 | 0.47 | 0.52 | 0.53 |
| `LIST concat APPEND 2x10` | 2.46 | 3.17 | 3.03 | 3.18 |
| `LIST concat APPEND 2x100` | 3.78 | 21.82 | 19.9 | 20.39 |
| `LIST concat APPEND 2x1000` | 37.12 | 223.51 | 200.29 | 202.68 |
| `LIST concat APPEND 2x10000` | 393.95 | 2269.13 | 2053.2 | 2066.44 |
| `LIST concat CONCAT 2x10` | 0.74 | 0.79 | 0.8 | 0.8 |
| `LIST concat CONCAT 2x100` | 3.55 | 1.68 | 1.61 | 1.62 |
| `LIST concat CONCAT 2x1000` | 35.93 | 10.55 | 9.92 | 9.85 |
| `LIST concat CONCAT 2x10000` | 423.21 | 98.54 | 91.18 | 91.96 |
| `LIST concat EVAL/LAPPEND 2x10` | 0.66 | 1.23 | 1.22 | 1.25 |
| `LIST concat EVAL/LAPPEND 2x100` | 3.62 | 2.56 | 2.43 | 2.46 |
| `LIST concat EVAL/LAPPEND 2x1000` | 26.68 | 16.2 | 14.88 | 14.89 |
| `LIST concat EVAL/LAPPEND 2x10000` | 340.73 | 150.94 | 154.4 | 154.42 |
| `LIST concat FOREACH/LAPPEND 2x10` | 0.52 | 1.3 | 1.43 | 1.47 |
| `LIST concat FOREACH/LAPPEND 2x100` | 3.11 | 5.47 | 6.67 | 6.59 |
| `LIST concat FOREACH/LAPPEND 2x1000` | 26.08 | 47.2 | 59.6 | 58.67 |
| `LIST concat FOREACH/LAPPEND 2x10000` | 308.03 | 468.59 | 593.26 | 583.91 |
| `LIST concat SET 2x10` | 0.77 | 2.7 | 2.49 | 2.66 |
| `LIST concat SET 2x100` | 3.73 | 19.69 | 17.68 | 18.26 |
| `LIST concat SET 2x1000` | 34.83 | 205.08 | 181.79 | 185.19 |
| `LIST concat SET 2x10000` | 431.49 | 2078.89 | 1855.55 | 1875.3 |
| `LIST exact search, first item` | 0.27 | 0.6 | 0.57 | 0.59 |
| `LIST exact search, last item` | 7.40 | 1.96 | 2.05 | 2.06 |
| `LIST exact search, middle item` | 3.67 | 1.02 | 1.02 | 1.03 |
| `LIST exact search, non-item` | 18.51 | 4.76 | 5.08 | 5.13 |
| `LIST exact search, typed item` | 5.25 | 1.53 | 1.67 | 1.68 |
| `LIST exact search, untyped item` | 7.30 | 1.96 | 2.06 | 2.06 |
| `LIST index first element` | 0.12 | 0.45 | 0.45 | 0.44 |
| `LIST index last element` | 0.12 | 0.45 | 0.45 | 0.44 |
| `LIST index middle element` | 0.12 | 0.45 | 0.45 | 0.44 |
| `LIST insert an item at "end"` | 7.32 | 3.25 | 3.22 | 3.13 |
| `LIST insert an item at middle` | 7.40 | 3.22 | 3.17 | 3.1 |
| `LIST insert an item at start` | 7.52 | 3.21 | 3.15 | 3.14 |
| `LIST iterate list` | 18.28 | 95.0 | 101.15 | 96.54 |
| `LIST join list` | 44.24 | 31.5 | 44.94 | 45.08 |
| `LIST large, early range` | 1.49 | 0.92 | 0.89 | 0.91 |
| `LIST large, late range` | 1.50 | 0.91 | 0.89 | 0.91 |
| `LIST length, pure list` | 0.12 | 0.46 | 0.45 | 0.45 |
| `LIST list` | 0.48 | 0.92 | 0.9 | 0.91 |
| `LIST lset foreach  l` | 77.36 | 128.01 | 136.45 | 137.62 |
| `LIST lset foreach  list` | 76.58 | 127.52 | 136.44 | 141.0 |
| `LIST lset foreach ""s l` | 17.03 | 19.39 | 22.01 | 21.92 |
| `LIST lset foreach ""s list` | 17.10 | 19.4 | 21.97 | 21.95 |
| `LIST regexp search, first item` | 0.94 | 0.64 | 0.62 | 0.62 |
| `LIST regexp search, last item` | 69.62 | 6.64 | 6.97 | 7.1 |
| `LIST regexp search, non-item` | 192.12 | 12.97 | 13.89 | 14.74 |
| `LIST remove first element` | 7.77 | 3.19 | 0.51 | 0.52 |
| `LIST remove in mixed list` | 7.42 | 2.99 | 3.37 | 3.32 |
| `LIST remove last element` | 7.63 | 3.2 | 3.2 | 3.11 |
| `LIST remove middle element` | 7.64 | 3.2 | 3.21 | 3.12 |
| `LIST replace first el with multiple` | 7.41 | 3.29 | 3.26 | 3.21 |
| `LIST replace first element` | 7.55 | 3.18 | 3.14 | 3.09 |
| `LIST replace in mixed list` | 7.43 | 3.02 | 3.42 | 3.34 |
| `LIST replace last el with multiple` | 7.78 | 3.28 | 3.31 | 3.14 |
| `LIST replace last element` | 7.77 | 3.17 | 3.23 | 3.07 |
| `LIST replace middle el with multiple` | 7.36 | 3.29 | 3.27 | 3.17 |
| `LIST replace middle element` | 7.58 | 3.19 | 3.21 | 3.12 |
| `LIST replace range` | 1.99 | 1.02 | 0.92 | 0.92 |
| `LIST reverse core` | 13.07 | 2.94 | 2.95 | 0.52 |
| `LIST reverse lappend` | 36.99 | 80.26 | 107.9 | 97.29 |
| `LIST small, early range` | 0.50 | 0.64 | 0.62 | 0.65 |
| `LIST small, late range` | 0.24 | 0.65 | 0.62 | 0.64 |
| `LIST sort` | 112.16 | 59.43 | 74.49 | 75.09 |
| `LIST sorted search, first item` | 0.31 | 0.65 | 0.67 | 0.65 |
| `LIST sorted search, last item` | 9.05 | 0.65 | 0.69 | 0.67 |
| `LIST sorted search, non-item` | 22.74 | 0.65 | 0.68 | 0.66 |
| `LIST sorted search, typed item` | 5.23 | 0.64 | 0.63 | 0.63 |
| `LIST typed sort` | 69.16 | 41.34 | 40.61 | 41.09 |
| `LOOP for (to 1000)` | 6.23 | 48.98 | 49.42 | 54.15 |
| `LOOP for, iterate list` | 13.47 | 62.82 | 74.35 | 69.93 |
| `LOOP for, iterate string` | 59.22 | 114.88 | 114.51 | 119.21 |
| `LOOP foreach, iterate list` | 12.25 | 27.39 | 28.06 | 28.16 |
| `LOOP foreach, iterate string` | 47.83 | 43.84 | 53.32 | 55.22 |
| `LOOP while (to 1000)` | 6.22 | 48.85 | 49.43 | 54.14 |
| `LOOP while 1 (to 1000)` | 3.78 | 51.79 | 48.95 | 53.57 |
| `MAP ([chars])-case regsub` | 1.62 | 10.1 | 4.63 | 10.81 |
| `MAP regsub -nocase, no match` | 37.94 | 73.2 | 80.76 | 119.15 |
| `MAP regsub 1 val` | 45.03 | 14.12 | 15.88 | 14.11 |
| `MAP regsub 1 val -nocase` | 45.74 | 43.44 | 47.59 | 64.75 |
| `MAP regsub 2 val` | 115.30 | 34.6 | 32.3 | 33.23 |
| `MAP regsub 2 val -nocase` | 116.88 | 86.92 | 93.4 | 129.66 |
| `MAP regsub 3 val` | 156.81 | 48.01 | 45.08 | 46.5 |
| `MAP regsub 3 val -nocase` | 159.37 | 123.5 | 132.52 | 184.35 |
| `MAP regsub 4 val` | 197.92 | 60.91 | 57.63 | 60.81 |
| `MAP regsub 4 val -nocase` | 199.07 | 158.14 | 170.35 | 237.95 |
| `MAP regsub short` | 1.43 | 1.19 | 1.16 | 1.2 |
| `MAP regsub, no match` | 38.58 | 15.84 | 15.47 | 15.72 |
| `MAP string -nocase, no match` | 23.46 | 98.79 | 101.25 | 140.21 |
| `MAP string 1 val` | 20.89 | 14.0 | 13.77 | 13.78 |
| `MAP string 1 val -nocase` | 20.38 | 42.58 | 48.24 | 64.37 |
| `MAP string 2 val` | 28.97 | 51.99 | 53.4 | 53.33 |
| `MAP string 2 val -nocase` | 31.05 | 97.97 | 98.2 | 128.9 |
| `MAP string 3 val` | 31.31 | 62.49 | 62.18 | 62.14 |
| `MAP string 3 val -nocase` | 35.58 | 127.79 | 129.06 | 168.66 |
| `MAP string 4 val` | 42.54 | 74.35 | 70.1 | 70.11 |
| `MAP string 4 val -nocase` | 46.94 | 153.57 | 172.92 | 204.76 |
| `MAP string short` | 0.58 | 0.95 | 0.93 | 0.92 |
| `MAP string, no match` | 22.64 | 41.13 | 47.92 | 47.89 |
| `MAP |-case regsub` | 1.24 | 3.94 | 4.3 | 4.18 |
| `MAP |-case strmap` | 0.47 | 0.91 | 0.91 | 0.92 |
| `MATRIX mult 5x5` | 11.32 | 27.01 | 27.02 | 26.34 |
| `MATRIX mult 10x10` | 80.31 | 161.58 | 162.95 | 156.08 |
| `MATRIX mult 15x15` | 209.69 | 496.92 | 498.07 | 475.82 |
| `MATRIX transposition-1` | 75.61 | 118.18 | 163.81 | 145.8 |
| `MTHD array stored proc call` | 0.28 | 0.52 | 0.53 | 0.53 |
| `MTHD call absolute` | 0.29 | 1.01 | 0.96 | 0.96 |
| `MTHD call relative` | 0.30 | 1.14 | 1.1 | 1.08 |
| `MTHD direct ns proc call` | 0.17 | 0.37 | 0.35 | 0.36 |
| `MTHD imported ns proc call` | 0.16 | 0.41 | 0.39 | 0.4 |
| `MTHD indirect proc eval` | 0.48 | 0.99 | 1.03 | 1.03 |
| `MTHD indirect proc eval #2` | 0.47 | 1.02 | 0.99 | 1.0 |
| `MTHD inline call` | 0.06 | 0.19 | 0.19 | 0.19 |
| `MTHD interp alias proc call` | 0.29 | 0.63 | 0.62 | 0.63 |
| `MTHD ns lookup call` | 3.15 | 2.39 | 2.65 | 2.62 |
| `MTHD switch method call` | 0.73 | 1.08 | 1.08 | 1.09 |
| `NS alternating` | 17.73 | 29.2 | 28.48 | 28.56 |
| `PROC do-nothing, no args` | 0.09 | 0.31 | 0.3 | 0.3 |
| `PROC do-nothing, one arg` | 0.10 | 0.33 | 0.31 | 0.32 |
| `PROC empty, no args` | 0.16 | 0.1 | 0.09 | 0.09 |
| `PROC empty, use args` | 0.19 | 0.1 | 0.09 | 0.09 |
| `PROC explicit return` | 0.10 | 0.33 | 0.32 | 0.32 |
| `PROC explicit return (2)` | 0.10 | 0.33 | 0.32 | 0.32 |
| `PROC explicit return (3)` | 0.10 | 0.33 | 0.31 | 0.32 |
| `PROC heavily commented` | 0.10 | 0.33 | 0.32 | 0.32 |
| `PROC implicit return` | 0.11 | 0.35 | 0.34 | 0.34 |
| `PROC implicit return (2)` | 0.10 | 0.34 | 0.32 | 0.33 |
| `PROC implicit return (3)` | 0.10 | 0.33 | 0.32 | 0.32 |
| `PROC local links with global` | 25.22 | 12.29 | 12.44 | 12.05 |
| `PROC local links with upvar` | 25.60 | 12.09 | 12.09 | 11.69 |
| `PROC local links with variable` | 26.03 | 11.49 | 11.59 | 11.19 |
| `RE 1-char long-end` | 2.15 | 4.63 | 4.8 | 4.77 |
| `RE 1-char long-end catching` | 2.56 | 6.48 | 6.72 | 6.7 |
| `RE 1-char long-middle` | 1.76 | 2.74 | 2.85 | 2.8 |
| `RE 1-char long-middle catching` | 2.10 | 4.58 | 4.76 | 4.73 |
| `RE 1-char long-start` | 1.42 | 0.81 | 0.88 | 0.82 |
| `RE 1-char long-start catching` | 1.79 | 2.65 | 2.78 | 2.76 |
| `RE 1-char short` | 0.59 | 0.84 | 0.88 | 0.83 |
| `RE 1-char short catching` | 0.97 | 2.66 | 2.78 | 2.74 |
| `RE basic` | 0.83 | 0.73 | 0.79 | 0.73 |
| `RE basic catching` | 1.14 | 8.14 | 8.08 | 3.22 |
| `RE c-comment long` | 19.47 | 4.94 | 5.11 | 5.04 |
| `RE c-comment long catching` | 19.69 | 14.39 | 15.08 | 14.77 |
| `RE c-comment long nomatch` | 3.85 | 8.39 | 8.53 | 8.6 |
| `RE c-comment long nomatch catching` | 3.93 | 8.6 | 8.72 | 8.78 |
| `RE c-comment long pmatch` | 22.51 | 8.99 | 9.34 | 9.29 |
| `RE c-comment long pmatch catching` | 22.62 | 9.31 | 9.51 | 9.49 |
| `RE c-comment many *s` | 43.02 | 9.13 | 9.47 | 9.4 |
| `RE c-comment many *s catching` | 43.41 | 26.56 | 27.51 | 27.16 |
| `RE c-comment nomatch` | 0.60 | 0.85 | 0.92 | 0.87 |
| `RE c-comment nomatch catching` | 0.65 | 1.05 | 1.09 | 1.05 |
| `RE c-comment simple` | 26.09 | 1.41 | 1.54 | 1.48 |
| `RE c-comment simple catching` | 26.42 | 5.31 | 5.83 | 5.67 |
| `RE count all matches` | 1.10 | 4.79 | 5.41 | 5.16 |
| `RE extract all matches` | 1.24 | 5.68 | 6.29 | 6.03 |
| `RE ini file` | 113.54 | 7405.7 | 7382.77 | 7429.5 |
| `RE ini file ng` | 51.73 | 53.79 | 54.03 | 49.57 |
| `RE literal regexp` | 3.54 | 1.04 | 1.18 | 1.1 |
| `RE n-char long-end` | 3.49 | 4.65 | 4.82 | 4.74 |
| `RE n-char long-end catching` | 3.92 | 6.94 | 7.2 | 7.18 |
| `RE n-char long-middle` | 3.09 | 2.75 | 2.87 | 2.79 |
| `RE n-char long-middle catching` | 3.44 | 5.05 | 5.26 | 5.18 |
| `RE n-char long-start` | 2.81 | 0.82 | 0.9 | 0.83 |
| `RE n-char long-start catching` | 3.19 | 3.09 | 3.26 | 3.21 |
| `RE n-char short` | 0.94 | 0.83 | 0.9 | 0.83 |
| `RE n-char short catching` | 1.28 | 2.94 | 3.11 | 3.07 |
| `RE static anchored match` | 0.54 | 0.35 | 0.33 | 0.34 |
| `RE static anchored match dot` | 0.55 | 0.37 | 0.36 | 0.36 |
| `RE static anchored nomatch` | 0.48 | 0.38 | 0.37 | 0.37 |
| `RE static anchored nomatch dot` | 0.52 | 0.35 | 0.34 | 0.34 |
| `RE static l-anchored match` | 0.49 | 0.36 | 0.35 | 0.35 |
| `RE static l-anchored nomatch` | 0.51 | 0.35 | 0.34 | 0.34 |
| `RE static long match` | 1.95 | 1.11 | 1.1 | 1.1 |
| `RE static long nomatch` | 2.35 | 1.54 | 1.53 | 1.53 |
| `RE static r-anchored match` | 0.53 | 0.37 | 0.36 | 0.36 |
| `RE static r-anchored nomatch` | 0.43 | 0.38 | 0.37 | 0.37 |
| `RE static short match` | 0.61 | 0.38 | 0.37 | 0.37 |
| `RE static short nomatch` | 0.39 | 0.37 | 0.37 | 0.37 |
| `RE var ***= directive match` | 0.88 | 0.79 | 0.82 | 0.78 |
| `RE var ***= directive nomatch` | 0.89 | 0.79 | 0.81 | 0.79 |
| `RE var . match` | 0.76 | 0.55 | 0.58 | 0.54 |
| `RE var [0-9] match` | 0.83 | 1.22 | 1.31 | 1.24 |
| `RE var \d match` | 0.83 | 1.22 | 1.31 | 1.23 |
| `RE var ^$ nomatch` | 9.68 | 0.54 | 0.56 | 0.53 |
| `RE var backtrack case` | 2.55 | 1.69 | 1.76 | 1.7 |
| `RE var-based regexp` | 3.61 | 1.12 | 1.25 | 1.16 |
| `READ 595K, cat` | 6314.86 | 11915.34 | 14642.31 | 10428.89 |
| `READ 595K, gets` | 3092.89 | 8387.43 | 9789.54 | 6876.97 |
| `READ 595K, glob-grep match` | 4461.37 | 10998.06 | 12534.14 | 9447.49 |
| `READ 595K, glob-grep nomatch` | 7638.26 | 10957.11 | 12448.43 | 9436.86 |
| `READ 595K, read` | 920.30 | 1413.61 | 1677.22 | 752.13 |
| `READ 595K, read & size` | 3263.63 | 1412.19 | 1677.83 | 752.83 |
| `READ 595K, read dyn buf` | 936.66 | 1420.64 | 1683.47 | 756.58 |
| `READ 595K, read small buf` | 919.57 | 27494.17 | 27608.97 | 26905.06 |
| `READ 3050b, cat` | 48.30 | 67.92 | 82.45 | 61.03 |
| `READ 3050b, gets` | 23.76 | 46.37 | 53.97 | 38.87 |
| `READ 3050b, glob-grep match` | 31.05 | 59.46 | 67.74 | 51.99 |
| `READ 3050b, glob-grep nomatch` | 47.39 | 59.28 | 67.46 | 51.86 |
| `READ 3050b, read` | 10.93 | 11.67 | 13.31 | 8.45 |
| `READ 3050b, read & size` | 21.91 | 12.26 | 14.1 | 9.22 |
| `READ 3050b, read dyn buf` | 12.98 | 13.35 | 15.19 | 10.12 |
| `READ 3050b, read small buf` | 11.21 | 141.46 | 143.49 | 138.66 |
| `READ bin 595K, cat` | 5962.63 | 7074.91 | 11094.06 | 9846.4 |
| `READ bin 595K, gets` | 2985.66 | 4803.2 | 5770.8 | 4980.97 |
| `READ bin 595K, glob-grep match` | 4295.09 | 5766.0 | 8136.23 | 6833.23 |
| `READ bin 595K, glob-grep nomatch` | 7530.00 | 5712.03 | 7705.74 | 6962.91 |
| `READ bin 595K, read` | 170.87 | 114.09 | 117.12 | 116.25 |
| `READ bin 595K, read & size` | 2572.64 | 114.81 | 117.77 | 116.84 |
| `READ bin 595K, read dyn buf` | 195.09 | 117.08 | 121.6 | 121.7 |
| `READ bin 595K, read small buf` | 176.60 | 22272.63 | 22142.03 | 22210.2 |
| `READ bin 3050b, cat` | 42.82 | 45.11 | 66.08 | 59.54 |
| `READ bin 3050b, gets` | 21.79 | 29.51 | 35.1 | 30.78 |
| `READ bin 3050b, glob-grep match` | 28.88 | 47.98 | 53.99 | 49.08 |
| `READ bin 3050b, glob-grep nomatch` | 52.17 | 47.8 | 53.7 | 48.8 |
| `READ bin 3050b, read` | 8.40 | 6.01 | 6.52 | 6.34 |
| `READ bin 3050b, read & size` | 19.89 | 6.64 | 7.46 | 7.24 |
| `READ bin 3050b, read dyn buf` | 10.11 | 7.59 | 8.38 | 7.88 |
| `READ bin 3050b, read small buf` | 8.83 | 115.14 | 115.77 | 115.93 |
| `SPLIT iter, 4000 uchars` | 198.03 | 198.06 | 245.7 | 251.57 |
| `SPLIT iter, 4010 chars` | 198.48 | 191.59 | 232.8 | 238.76 |
| `SPLIT iter, rand 100 c` | 5.87 | 15.61 | 16.3 | 16.79 |
| `SPLIT iter, rand 1000 c` | 53.83 | 90.51 | 100.24 | 102.57 |
| `SPLIT iter, rand 10000 c` | 553.40 | 621.54 | 705.99 | 724.6 |
| `SPLIT on 'c', 4000 uchars` | 16.93 | 12.56 | 13.5 | 13.56 |
| `SPLIT on 'c', 4010 chars` | 15.20 | 12.4 | 13.28 | 13.41 |
| `SPLIT on 'cz', 4000 uchars` | 21.83 | 46.36 | 49.1 | 49.85 |
| `SPLIT on 'cz', 4010 chars` | 20.16 | 42.05 | 45.91 | 46.06 |
| `SPLIT on 'cû', 4000 uchars` | 72.18 | 63.97 | 60.1 | 60.88 |
| `SPLIT on 'cû', 4010 chars` | 58.76 | 46.73 | 44.53 | 44.64 |
| `SPLIT, 4000 uchars` | 120.71 | 84.52 | 123.17 | 130.03 |
| `SPLIT, 4010 chars` | 117.43 | 77.5 | 109.68 | 116.25 |
| `STR append` | 3.52 | 1.44 | 2.01 | 1.96 |
| `STR append (1KB + 1KB)` | 1.62 | 0.96 | 0.97 | 0.97 |
| `STR append (1MB + (1b+1K+1b)*100)` | 1054.63 | 207.73 | 203.23 | 196.54 |
| `STR append (1MB + 1KB)` | 803.99 | 170.11 | 115.27 | 143.29 |
| `STR append (1MB + 1KB*20)` | 986.11 | 179.88 | 120.81 | 136.98 |
| `STR append (1MB + 1KB*1000)` | 1520.23 | 320.28 | 318.88 | 327.18 |
| `STR append (1MB + 1MB*3)` | 2680.20 | 705.23 | 722.2 | 722.11 |
| `STR append (1MB + 1MB*5)` | 3065.46 | 956.03 | 960.3 | 1002.19 |
| `STR append (1MB + 2b*1000)` | 1031.09 | 169.02 | 209.6 | 208.31 |
| `STR append (10KB + 1KB)` | 9.81 | 1.56 | 1.54 | 1.53 |
| `STR first (failure)` | 16.92 | 4.19 | 4.5 | 4.5 |
| `STR first (failure) utf` | 6.19 | 4.13 | 4.49 | 4.49 |
| `STR first (success)` | 0.37 | 0.49 | 0.51 | 0.51 |
| `STR first (success) utf` | 0.39 | 0.49 | 0.51 | 0.5 |
| `STR first (total failure)` | 16.91 | 3.82 | 3.86 | 3.86 |
| `STR first (total failure) utf` | 19.37 | 3.81 | 3.85 | 3.84 |
| `STR index 0` | 0.22 | 0.58 | 0.54 | 0.55 |
| `STR index 100` | 0.23 | 0.55 | 0.54 | 0.55 |
| `STR index 500` | 0.22 | 0.55 | 0.54 | 0.55 |
| `STR info locals match` | 25.10 | 17.4 | 17.88 | 17.23 |
| `STR last (failure)` | 16.95 | 4.19 | 4.49 | 4.5 |
| `STR last (success)` | 0.26 | 0.48 | 0.49 | 0.49 |
| `STR last (total failure)` | 16.92 | 3.82 | 3.83 | 3.83 |
| `STR length (==4010)` | 0.12 | 0.43 | 0.42 | 0.43 |
| `STR length growing (1000)` | 40.08 | 60.97 | 75.43 | 76.94 |
| `STR length growing uc (1000)` | 40.98 | 63.73 | 71.47 | 73.93 |
| `STR length of a LIST` | 25.92 | 0.43 | 0.42 | 0.42 |
| `STR length static str` | 0.15 | 0.33 | 0.32 | 0.33 |
| `STR match, complex (failure)` | 26.70 | 4.82 | 4.86 | 4.86 |
| `STR match, complex (success early)` | 0.43 | 0.5 | 0.49 | 0.5 |
| `STR match, complex (success late)` | 27.89 | 5.83 | 5.9 | 5.9 |
| `STR match, complex (total failure)` | 25.42 | 3.83 | 3.82 | 3.83 |
| `STR match, exact (failure)` | 0.16 | 0.38 | 0.36 | 0.37 |
| `STR match, exact (success)` | 0.22 | 0.35 | 0.34 | 0.34 |
| `STR match, exact -nocase (failure)` | 0.21 | 0.36 | 0.35 | 0.36 |
| `STR match, exact -nocase (success)` | 0.29 | 0.46 | 0.46 | 0.55 |
| `STR match, recurse (fail backtrack)` | 1.74 | 31.64 | 1.96 | 22.5 |
| `STR match, recurse (fail bt1)` | 1.76 | 32.48 | 1.98 | 23.18 |
| `STR match, recurse (fail bt2)` | 1.84 | 32.38 | 1.96 | 22.99 |
| `STR match, recurse (fail ranchor)` | 25.45 | 6055.99 | 3.84 | 6057.58 |
| `STR match, recurse (success bt2)` | 3.56 | 4.31 | 3.71 | 3.62 |
| `STR match, recurse2 (fail)` | 26.69 | 7602.09 | 4.87 | 7674.17 |
| `STR match, recurse2 (success)` | 26.68 | 4.84 | 4.88 | 4.88 |
| `STR match, simple (failure)` | 0.16 | 0.37 | 0.36 | 0.37 |
| `STR match, simple (success)` | 0.18 | 0.38 | 0.37 | 0.37 |
| `STR range, index 100..200 of 4010` | 0.19 | 0.52 | 0.51 | 0.52 |
| `STR repeat, 4010 chars * 10` | 10.91 | 1.72 | 111.7 | 111.86 |
| `STR repeat, 4010 chars * 100` | 96.74 | 11.68 | 1055.34 | 1057.86 |
| `STR repeat, abcdefghij * 10` | 0.23 | 0.54 | 0.64 | 0.64 |
| `STR repeat, abcdefghij * 100` | 0.60 | 1.0 | 0.71 | 0.72 |
| `STR repeat, abcdefghij * 1000` | 4.53 | 5.52 | 1.0 | 1.01 |
| `STR replace, equal replacement` | 1.58 | 0.86 | 1.15 | 1.17 |
| `STR replace, longer replacement` | 1.56 | 0.86 | 1.17 | 1.18 |
| `STR replace, no replacement` | 1.53 | 0.8 | 1.06 | 1.07 |
| `STR reverse core, 10 c` | 0.25 | 0.68 | 0.68 | 0.68 |
| `STR reverse core, 10 uc` | 0.25 | 0.69 | 0.67 | 0.68 |
| `STR reverse core, 100 c` | 0.61 | 0.83 | 0.73 | 0.74 |
| `STR reverse core, 100 uc` | 0.66 | 0.83 | 0.74 | 0.74 |
| `STR reverse core, 400 c` | 1.96 | 1.25 | 0.98 | 0.99 |
| `STR reverse core, 400 uc` | 2.16 | 1.26 | 0.97 | 0.98 |
| `STR reverse iter/append, 10 c` | 1.27 | 2.3 | 2.5 | 2.54 |
| `STR reverse iter/append, 10 uc` | 1.27 | 2.29 | 2.51 | 2.54 |
| `STR reverse iter/append, 100 c` | 10.88 | 16.01 | 18.11 | 18.56 |
| `STR reverse iter/append, 100 uc` | 30.95 | 16.19 | 18.31 | 18.79 |
| `STR reverse iter/append, 400 c` | 37.82 | 61.09 | 69.67 | 71.4 |
| `STR reverse iter/append, 400 uc` | 47.02 | 61.61 | 70.0 | 72.01 |
| `STR reverse iter/set, 10 c` | 1.35 | 2.59 | 3.38 | 3.43 |
| `STR reverse iter/set, 10 uc` | 1.36 | 2.59 | 3.33 | 3.41 |
| `STR reverse iter/set, 100 c` | 16.98 | 20.57 | 30.18 | 30.07 |
| `STR reverse iter/set, 100 uc` | 36.49 | 20.91 | 30.24 | 30.26 |
| `STR reverse iter/set, 400 c` | 76.36 | 80.33 | 119.83 | 120.72 |
| `STR reverse iter/set, 400 uc` | 87.40 | 81.53 | 120.79 | 121.57 |
| `STR reverse recursive, 10 c` | 2.64 | 6.02 | 6.38 | 6.27 |
| `STR reverse recursive, 10 uc` | 2.66 | 6.0 | 6.37 | 6.27 |
| `STR reverse recursive, 100 c` | 32.66 | 56.15 | 61.02 | 60.17 |
| `STR reverse recursive, 100 uc` | 34.98 | 56.31 | 61.19 | 60.37 |
| `STR reverse recursive, 400 c` | 162.35 | 235.11 | 265.08 | 262.29 |
| `STR reverse recursive, 400 uc` | 190.26 | 235.36 | 264.71 | 261.79 |
| `STR str $a eq $b` | 0.55 | 0.71 | 0.69 | 0.7 |
| `STR str $a eq $b (same obj)` | 0.51 | 0.67 | 0.66 | 0.66 |
| `STR str $a equal ""` | 0.37 | 0.51 | 0.5 | 0.46 |
| `STR str $a ne $b` | 0.57 | 0.75 | 0.74 | 0.76 |
| `STR str $a ne $b (same obj)` | 0.51 | 0.64 | 0.63 | 0.63 |
| `STR str num == ""` | 0.53 | 0.54 | 0.54 | 0.46 |
| `STR strcmp bin long eq` | 12.31 | 3.03 | 3.01 | 3.05 |
| `STR strcmp bin long neq` | 12.33 | 3.15 | 3.11 | 3.18 |
| `STR strcmp bin long neqS` | 6.21 | 1.81 | 1.77 | 1.79 |
| `STR strcmp bin short eq` | 1.08 | 1.28 | 1.3 | 1.29 |
| `STR streq bin long eq` | 11.96 | 3.12 | 3.09 | 3.18 |
| `STR streq bin long neq` | 12.13 | 3.14 | 3.13 | 3.22 |
| `STR streq bin long neqS` | 5.73 | 1.77 | 1.75 | 1.81 |
| `STR streq bin short eq` | 1.07 | 1.36 | 1.38 | 1.37 |
| `STR string compare` | 0.43 | 0.76 | 0.74 | 0.74 |
| `STR string compare ""` | 0.49 | 0.6 | 0.6 | 0.61 |
| `STR string compare long` | 13.84 | 1.24 | 1.26 | 1.25 |
| `STR string compare long (same obj)` | 0.37 | 0.6 | 0.61 | 0.61 |
| `STR string compare mixed long` | 14.80 | 14.35 | 4.95 | 4.93 |
| `STR string compare uni long` | 15.83 | 17.27 | 14.11 | 14.1 |
| `STR string equal ""` | 0.50 | 0.57 | 0.56 | 0.5 |
| `STR string equal long (!= len)` | 3.18 | 1.44 | 4.93 | 4.91 |
| `STR string equal long (== len)` | 2.42 | 1.31 | 1.31 | 1.32 |
| `STR string equal long (same obj)` | 2.33 | 0.68 | 0.67 | 0.68 |
| `STR string equal mixed long` | 2.40 | 1.26 | 1.28 | 1.27 |
| `STR string equal uni long` | 2.76 | 1.93 | 3.03 | 3.0 |
| `STR/LIST length, obj shimmer` | 52.04 | 113.28 | 101.75 | 101.83 |
| `SWITCH 1st true` | 0.17 | 0.44 | 0.43 | 0.45 |
| `SWITCH 2nd true` | 0.19 | 0.44 | 0.43 | 0.45 |
| `SWITCH 9th true` | 0.34 | 0.44 | 0.42 | 0.44 |
| `SWITCH default true` | 0.31 | 0.43 | 0.41 | 0.43 |
| `UNSET catch var !exist` | 0.61 | 3.66 | 4.41 | 4.41 |
| `UNSET catch var exists` | 0.28 | 0.39 | 0.37 | 0.37 |
| `UNSET info check var !exist` | 0.12 | 0.38 | 0.37 | 0.37 |
| `UNSET info check var exists` | 0.20 | 0.39 | 0.37 | 0.37 |
| `UNSET nocomplain var !exist` | 0.17 | 0.37 | 0.35 | 0.35 |
| `UNSET nocomplain var exists` | 0.18 | 0.35 | 0.34 | 0.34 |
| `UNSET var exists` | 0.17 | 0.36 | 0.34 | 0.34 |
| `VAR 'array set' of 100 elems` | 17.21 | 6.97 | 7.45 | 7.42 |
| `VAR 100 'set's in array` | 5.05 | 3.42 | 3.74 | 3.71 |
| `VAR access global` | 0.25 | 0.52 | 0.52 | 0.52 |
| `VAR access local proc arg` | 0.16 | 0.41 | 0.4 | 0.4 |
| `VAR access locally set` | 0.17 | 0.41 | 0.4 | 0.4 |
| `VAR access upvar` | 0.30 | 0.55 | 0.52 | 0.53 |
| `VAR incr global var 1000x` | 154.17 | 148.2 | 153.33 | 153.13 |
| `VAR incr local var 1000x` | 152.94 | 142.43 | 148.5 | 147.42 |
| `VAR incr upvar var 1000x` | 142.55 | 147.74 | 152.77 | 154.74 |
| `VAR mset` | 0.51 | 0.56 | 0.55 | 0.57 |
| `VAR mset (foreach)` | 0.26 | 0.54 | 0.53 | 0.54 |
| `VAR ref absolute` | 15.56 | 32.18 | 33.86 | 32.46 |
| `VAR ref local` | 0.25 | 2.29 | 2.37 | 2.44 |
| `VAR ref variable` | 2.02 | 2.61 | 2.75 | 2.88 |
| `VAR set array element` | 0.24 | 0.47 | 0.47 | 0.47 |
| `VAR set scalar` | 0.11 | 0.35 | 0.34 | 0.35 |
| `WORDCOUNT wc1` | 83.00 | 135.88 | 150.12 | 144.09 |
| `WORDCOUNT wc2` | 12.58 | 42.7 | 43.93 | 42.69 |
| `WORDCOUNT wc3` | 10.38 | 39.03 | 39.79 | 38.46 |

</details>

## Intel Core i7-6700K, Linux, x86-64

To come.

## Apple M1, macOS, arm64

Apple M1, Darwin 27.0.0 arm64. ztcl 1.0.0-beta.12 (9.1.0) aarch64-macos-none fast, tclsh 8.6.16, tclsh 9.0.5, tclsh 9.1.0. tclbench dda1bacf, 2026-12-07.

Of the 516 benchmarks that tclsh 9.1.0 runs with no error and times, ztcl gives the same result in 479, another result in 37, and an error or no time in 0. 3 more give an error or no time in tclsh 9.1.0.

Each number is the time of tclsh divided by the time of ztcl: above 1, ztcl is faster. It is the geometric mean over the benchmarks with the same result.

| File | Benchmarks | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---:|---:|---:|---:|
| **All** | 479 | 1.49 | 1.53 | 1.56 |
| array | 3 | 3.56 | 3.82 | 3.90 |
| catch | 5 | 3.54 | 3.89 | 3.85 |
| conditional | 20 | 2.29 | 2.43 | 2.46 |
| data | 4 | 2.08 | 2.47 | 2.46 |
| eval | 7 | 4.34 | 4.40 | 4.81 |
| expr | 33 | 2.34 | 2.48 | 2.47 |
| fcopy | 2 | 0.68 | 0.96 | 0.63 |
| file | 24 | 1.17 | 1.39 | 1.36 |
| format | 1 | 4.28 | 4.59 | 4.63 |
| heapsort | 6 | 1.37 | 1.64 | 1.61 |
| klist | 9 | 1.25 | 1.28 | 1.27 |
| list | 71 | 0.97 | 0.98 | 0.94 |
| loops | 7 | 5.56 | 6.73 | 6.59 |
| map | 25 | 1.79 | 1.83 | 2.00 |
| matrix | 4 | 2.00 | 2.29 | 2.19 |
| methods | 11 | 2.06 | 2.27 | 2.18 |
| namespace | 1 | 1.75 | 1.91 | 1.76 |
| proc | 14 | 1.86 | 2.01 | 1.83 |
| read | 32 | 1.81 | 2.16 | 1.66 |
| regexp | 55 | 1.09 | 1.14 | 1.13 |
| split | 16 | 1.72 | 1.99 | 1.96 |
| string | 103 | 1.20 | 1.04 | 1.29 |
| unset | 7 | 2.58 | 2.66 | 2.63 |
| vars | 16 | 1.79 | 1.94 | 1.93 |
| wordcount | 3 | 2.24 | 2.36 | 2.30 |

Another result: `EXPR rand range`, `FILE glob  tmpdir (60 entries)`, `KLIST shuffle0 llength 10`, `KLIST shuffle0 llength 100`, `KLIST shuffle0 llength 1000`, `KLIST shuffle0 llength 10000`, `KLIST shuffle1-s llength 10`, `KLIST shuffle1-s llength 100`, `KLIST shuffle1-s llength 1000`, `KLIST shuffle1a llength 10`, `KLIST shuffle1a llength 100`, `KLIST shuffle1a llength 1000`, `KLIST shuffle1a llength 10000`, `KLIST shuffle2 llength 10`, `KLIST shuffle2 llength 100`, `KLIST shuffle2 llength 1000`, `KLIST shuffle2 llength 10000`, `KLIST shuffle3 llength 10`, `KLIST shuffle3 llength 100`, `KLIST shuffle3 llength 1000`, `KLIST shuffle3 llength 10000`, `KLIST shuffle4 llength 10`, `KLIST shuffle4 llength 100`, `KLIST shuffle4 llength 1000`, `KLIST shuffle4 llength 10000`, `KLIST shuffle5-s llength 10`, `KLIST shuffle5-s llength 100`, `KLIST shuffle5-s llength 1000`, `KLIST shuffle5a llength 10`, `KLIST shuffle5a llength 100`, `KLIST shuffle5a llength 1000`, `KLIST shuffle5a llength 10000`, `KLIST shuffle6 llength 10`, `KLIST shuffle6 llength 100`, `KLIST shuffle6 llength 1000`, `KLIST shuffle6 llength 10000`, `MATRIX transposition-0`.

An error or no time in tclsh 9.1.0: `FCOPY binary: 160K`, `MAP http mapReply`, `TRACE no trace set`.

<details><summary>The time of each benchmark</summary>

Microseconds for each iteration. Lower is faster.

| Benchmark | ztcl | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---:|---:|---:|---:|
| `ARRAY format genKeys 50` | 3.73 | 17.77 | 19.48 | 19.87 |
| `ARRAY format genKeys 500` | 37.05 | 160.79 | 163.4 | 171.11 |
| `ARRAY makeHash 500 50` | 1973.12 | 4310.48 | 4777.22 | 4770.76 |
| `CATCH error, complex` | 0.23 | 1.25 | 1.48 | 1.49 |
| `CATCH no catch used` | 0.12 | 0.41 | 0.43 | 0.42 |
| `CATCH return error` | 0.29 | 1.24 | 1.47 | 1.47 |
| `CATCH return except` | 0.16 | 0.44 | 0.45 | 0.46 |
| `CATCH return ok` | 0.17 | 0.43 | 0.46 | 0.44 |
| `DATA access in a list` | 7.66 | 19.95 | 25.17 | 24.11 |
| `DATA access in an array` | 31.48 | 32.35 | 40.93 | 40.2 |
| `DATA create in a list` | 6.47 | 24.95 | 28.11 | 29.09 |
| `DATA create in an array` | 29.38 | 52.81 | 59.11 | 59.9 |
| `EVAL cmd and mixed lists` | 13.87 | 185.21 | 180.54 | 179.94 |
| `EVAL cmd eval as list` | 0.11 | 0.3 | 0.32 | 0.31 |
| `EVAL cmd eval as string` | 0.22 | 1.16 | 1.06 | 1.11 |
| `EVAL cmd eval in list obj var` | 0.21 | 0.56 | 0.6 | 0.59 |
| `EVAL cmd eval in list obj {*}` | 0.32 | 0.44 | 0.42 | 0.43 |
| `EVAL list cmd and mixed lists` | 2.81 | 178.94 | 180.85 | 284.25 |
| `EVAL list cmd and pure lists` | 2.79 | 1.85 | 2.0 | 2.34 |
| `EXPR $a != $b dbl` | 0.15 | 0.21 | 0.23 | 0.23 |
| `EXPR $a != $b int` | 0.04 | 0.2 | 0.22 | 0.22 |
| `EXPR $a != $b str (!= len)` | 0.38 | 0.32 | 0.36 | 0.36 |
| `EXPR $a != $b str (== len)` | 0.41 | 0.32 | 0.36 | 0.36 |
| `EXPR $a == $b dbl` | 0.15 | 0.21 | 0.22 | 0.23 |
| `EXPR $a == $b int` | 0.04 | 0.2 | 0.22 | 0.22 |
| `EXPR $a == $b str (!= len)` | 0.38 | 0.32 | 0.36 | 0.36 |
| `EXPR $a == $b str (== len)` | 0.38 | 0.32 | 0.36 | 0.36 |
| `EXPR abs as expr` | 0.09 | 0.17 | 0.18 | 0.17 |
| `EXPR abs builtin` | 0.07 | 0.2 | 0.21 | 0.21 |
| `EXPR braced` | 0.18 | 0.54 | 0.55 | 0.54 |
| `EXPR builtin dyn` | 0.76 | 1.46 | 1.56 | 1.72 |
| `EXPR builtin sin` | 0.08 | 0.25 | 0.26 | 0.25 |
| `EXPR cast double` | 0.06 | 0.25 | 0.25 | 0.25 |
| `EXPR cast int` | 0.07 | 0.28 | 0.26 | 0.25 |
| `EXPR fifty operands` | 0.11 | 0.53 | 0.59 | 0.58 |
| `EXPR incr with expr` | 0.04 | 0.14 | 0.14 | 0.14 |
| `EXPR incr with incr` | 0.04 | 0.13 | 0.14 | 0.13 |
| `EXPR inline` | 0.13 | 0.51 | 0.52 | 0.51 |
| `EXPR one operand` | 0.04 | 0.13 | 0.14 | 0.13 |
| `EXPR rand range func` | 0.13 | 0.48 | 0.46 | 0.44 |
| `EXPR ten operands` | 0.05 | 0.21 | 0.22 | 0.21 |
| `EXPR unbraced` | 1.91 | 3.01 | 3.35 | 3.63 |
| `EXPR unbraced long` | 10.01 | 9.26 | 10.37 | 10.6 |
| `EXPR UpdStrOfDbl+1.23 prec0` | 0.16 | 0.28 | 0.3 | 0.3 |
| `EXPR UpdStrOfDbl+1.23 prec12` | 0.16 | 0.33 | 0.3 | 0.3 |
| `EXPR UpdStrOfDbl+1.23 prec17` | 0.16 | 0.33 | 0.31 | 0.3 |
| `EXPR UpdStrOfDbl+1e-4 prec0` | 0.16 | 0.39 | 0.41 | 0.4 |
| `EXPR UpdStrOfDbl+1e-4 prec12` | 0.16 | 0.34 | 0.41 | 0.4 |
| `EXPR UpdStrOfDbl+1e-4 prec17` | 0.16 | 0.41 | 0.41 | 0.41 |
| `EXPR UpdStrOfDbl+1e27 prec0` | 0.25 | 0.62 | 0.63 | 0.61 |
| `EXPR UpdStrOfDbl+1e27 prec12` | 0.16 | 0.33 | 0.62 | 0.61 |
| `EXPR UpdStrOfDbl+1e27 prec17` | 0.16 | 0.69 | 0.62 | 0.61 |
| `FCOPY encoding: 160K` | 952.84 | 750.58 | 741.78 | 588.84 |
| `FCOPY std: 160K` | 586.23 | 342.02 | 688.92 | 379.88 |
| `FILE exec interp` | 3181.53 | 8438.68 | 13331.44 | 12939.19 |
| `FILE exec interp: pkg require` | 3367.83 | 11075.67 | 16156.72 | 16134.63 |
| `FILE exists tmpfile (obj)` | 1.51 | 1.17 | 1.21 | 1.16 |
| `FILE exists ~` | 1.07 | 0.51 | 0.55 | 0.52 |
| `FILE exists! tmpfile (obj)` | 1.48 | 1.21 | 1.24 | 1.18 |
| `FILE exists! tmpfile (str)` | 1.50 | 1.43 | 1.65 | 1.56 |
| `FILE glob / all subcommands` | 4153.09 | 3268.43 | 3649.25 | 3693.14 |
| `FILE glob / atime` | 164.24 | 172.52 | 198.18 | 194.45 |
| `FILE glob / attributes` | 2708.55 | 1071.56 | 1112.1 | 1112.37 |
| `FILE glob / dirname` | 49.77 | 56.98 | 58.65 | 56.37 |
| `FILE glob / executable` | 162.91 | 244.39 | 278.5 | 277.89 |
| `FILE glob / exists` | 162.81 | 142.54 | 176.09 | 171.45 |
| `FILE glob / extension` | 49.73 | 58.16 | 61.24 | 58.73 |
| `FILE glob / isdirectory` | 162.92 | 163.94 | 198.35 | 194.01 |
| `FILE glob / isfile` | 163.93 | 163.9 | 204.18 | 193.99 |
| `FILE glob / mtime` | 165.84 | 163.32 | 242.92 | 195.6 |
| `FILE glob / owned` | 173.51 | 170.65 | 437.58 | 412.34 |
| `FILE glob / readable` | 164.87 | 592.21 | 622.38 | 623.66 |
| `FILE glob / rootname` | 53.41 | 60.93 | 63.31 | 64.64 |
| `FILE glob / size` | 167.26 | 163.53 | 198.58 | 203.84 |
| `FILE glob / tail` | 54.58 | 55.85 | 58.23 | 59.66 |
| `FILE glob / writable` | 167.42 | 574.29 | 603.68 | 597.77 |
| `FILE recurse / -dir` | 1106.66 | 1010.0 | 1196.7 | 1207.71 |
| `FILE recurse / cd` | 1216.51 | 2896.11 | 3122.83 | 3202.56 |
| `FORMAT gen` | 0.08 | 0.34 | 0.37 | 0.37 |
| `HEAPSORT size 10` | 8.82 | 8.17 | 9.8 | 9.72 |
| `HEAPSORT size 50` | 81.00 | 71.49 | 86.09 | 84.95 |
| `HEAPSORT size 100` | 196.95 | 175.15 | 210.64 | 208.39 |
| `HEAPSORT2 size 10` | 3.28 | 7.09 | 8.47 | 8.31 |
| `HEAPSORT2 size 50` | 29.13 | 59.25 | 71.28 | 69.87 |
| `HEAPSORT2 size 100` | 69.82 | 143.21 | 167.79 | 165.0 |
| `IF 1/0 check` | 0.05 | 0.15 | 0.15 | 0.15 |
| `IF else true al` | 0.48 | 0.32 | 0.36 | 0.38 |
| `IF else true numeric` | 0.05 | 0.23 | 0.24 | 0.25 |
| `IF elseif true al` | 0.50 | 0.32 | 0.35 | 0.37 |
| `IF elseif true numeric` | 0.05 | 0.25 | 0.27 | 0.27 |
| `IF if false al/al` | 0.34 | 0.25 | 0.28 | 0.28 |
| `IF if false al/num` | 0.32 | 0.25 | 0.28 | 0.28 |
| `IF if false num/num` | 0.05 | 0.2 | 0.21 | 0.21 |
| `IF if true al` | 0.26 | 0.24 | 0.25 | 0.25 |
| `IF if true al/al` | 0.34 | 0.24 | 0.26 | 0.26 |
| `IF if true num/num` | 0.05 | 0.23 | 0.24 | 0.24 |
| `IF if true numeric` | 0.05 | 0.21 | 0.22 | 0.23 |
| `IF multi 1st true` | 0.05 | 0.21 | 0.22 | 0.23 |
| `IF multi 2nd true` | 0.05 | 0.24 | 0.26 | 0.26 |
| `IF multi 9th true` | 0.06 | 0.43 | 0.46 | 0.47 |
| `IF multi default true` | 0.06 | 0.41 | 0.45 | 0.46 |
| `KLIST shuffle0 llength 1` | 0.56 | 0.92 | 0.99 | 0.96 |
| `KLIST shuffle1-s llength 1` | 0.77 | 0.66 | 0.63 | 0.63 |
| `KLIST shuffle1a llength 1` | 0.48 | 0.86 | 0.84 | 0.82 |
| `KLIST shuffle2 llength 1` | 0.94 | 0.78 | 0.84 | 0.81 |
| `KLIST shuffle3 llength 1` | 0.82 | 0.67 | 0.68 | 0.68 |
| `KLIST shuffle4 llength 1` | 0.64 | 0.7 | 0.71 | 0.71 |
| `KLIST shuffle5-s llength 1` | 0.43 | 0.54 | 0.53 | 0.52 |
| `KLIST shuffle5a llength 1` | 0.38 | 0.64 | 0.63 | 0.62 |
| `KLIST shuffle6 llength 1` | 0.09 | 0.17 | 0.2 | 0.2 |
| `LIST append to list` | 0.11 | 0.19 | 0.21 | 0.2 |
| `LIST concat APPEND 2x10` | 0.39 | 1.27 | 1.3 | 1.26 |
| `LIST concat APPEND 2x100` | 1.66 | 8.81 | 8.19 | 8.33 |
| `LIST concat APPEND 2x1000` | 14.29 | 90.36 | 86.41 | 86.95 |
| `LIST concat APPEND 2x10000` | 166.09 | 917.21 | 875.18 | 1218.77 |
| `LIST concat CONCAT 2x10` | 0.27 | 0.32 | 0.33 | 0.33 |
| `LIST concat CONCAT 2x100` | 1.45 | 1.07 | 1.05 | 1.05 |
| `LIST concat CONCAT 2x1000` | 13.61 | 9.03 | 8.64 | 8.63 |
| `LIST concat CONCAT 2x10000` | 153.85 | 89.14 | 85.17 | 84.8 |
| `LIST concat EVAL/LAPPEND 2x10` | 0.28 | 0.51 | 0.52 | 0.52 |
| `LIST concat EVAL/LAPPEND 2x100` | 0.85 | 1.65 | 1.61 | 1.61 |
| `LIST concat EVAL/LAPPEND 2x1000` | 7.65 | 13.69 | 12.98 | 12.96 |
| `LIST concat EVAL/LAPPEND 2x10000` | 81.46 | 134.24 | 127.77 | 127.29 |
| `LIST concat FOREACH/LAPPEND 2x10` | 0.25 | 0.5 | 0.59 | 0.6 |
| `LIST concat FOREACH/LAPPEND 2x100` | 1.36 | 2.59 | 3.13 | 3.17 |
| `LIST concat FOREACH/LAPPEND 2x1000` | 12.72 | 24.63 | 28.85 | 29.23 |
| `LIST concat FOREACH/LAPPEND 2x10000` | 137.37 | 250.36 | 284.32 | 287.4 |
| `LIST concat SET 2x10` | 0.35 | 1.06 | 1.04 | 1.08 |
| `LIST concat SET 2x100` | 1.52 | 7.73 | 7.27 | 7.46 |
| `LIST concat SET 2x1000` | 13.58 | 83.56 | 78.36 | 79.51 |
| `LIST concat SET 2x10000` | 151.12 | 844.02 | 797.84 | 805.19 |
| `LIST exact search, first item` | 0.10 | 0.23 | 0.24 | 0.24 |
| `LIST exact search, last item` | 2.93 | 0.99 | 1.05 | 1.05 |
| `LIST exact search, middle item` | 1.44 | 0.43 | 0.47 | 0.47 |
| `LIST exact search, non-item` | 7.57 | 2.23 | 2.4 | 2.4 |
| `LIST exact search, typed item` | 1.04 | 0.64 | 0.69 | 0.69 |
| `LIST exact search, untyped item` | 3.00 | 1.01 | 1.05 | 1.05 |
| `LIST index first element` | 0.05 | 0.18 | 0.18 | 0.18 |
| `LIST index last element` | 0.05 | 0.17 | 0.18 | 0.18 |
| `LIST index middle element` | 0.05 | 0.18 | 0.18 | 0.18 |
| `LIST insert an item at "end"` | 3.15 | 1.3 | 1.0 | 0.98 |
| `LIST insert an item at middle` | 3.07 | 1.78 | 0.99 | 0.97 |
| `LIST insert an item at start` | 3.03 | 1.1 | 0.98 | 0.99 |
| `LIST iterate list` | 12.76 | 44.82 | 52.8 | 50.21 |
| `LIST join list` | 18.69 | 17.55 | 25.75 | 25.79 |
| `LIST large, early range` | 0.54 | 0.39 | 0.39 | 0.39 |
| `LIST large, late range` | 0.57 | 0.38 | 0.39 | 0.39 |
| `LIST length, pure list` | 0.05 | 0.17 | 0.18 | 0.18 |
| `LIST list` | 0.19 | 0.37 | 0.4 | 0.39 |
| `LIST lset foreach  l` | 25.32 | 50.27 | 55.78 | 53.22 |
| `LIST lset foreach  list` | 25.33 | 50.27 | 53.55 | 53.25 |
| `LIST lset foreach ""s l` | 9.86 | 8.35 | 10.69 | 10.13 |
| `LIST lset foreach ""s list` | 9.75 | 8.35 | 10.67 | 10.12 |
| `LIST regexp search, first item` | 0.30 | 0.26 | 0.26 | 0.26 |
| `LIST regexp search, last item` | 27.38 | 4.1 | 4.03 | 4.32 |
| `LIST regexp search, non-item` | 66.31 | 8.22 | 7.82 | 8.33 |
| `LIST remove first element` | 3.28 | 1.14 | 0.21 | 0.2 |
| `LIST remove in mixed list` | 3.08 | 1.07 | 1.05 | 1.11 |
| `LIST remove last element` | 3.34 | 1.04 | 0.98 | 0.97 |
| `LIST remove middle element` | 3.27 | 1.05 | 0.98 | 0.97 |
| `LIST replace first el with multiple` | 3.03 | 1.09 | 1.08 | 1.04 |
| `LIST replace first element` | 3.40 | 1.05 | 0.98 | 0.97 |
| `LIST replace in mixed list` | 3.27 | 1.08 | 1.05 | 1.11 |
| `LIST replace last el with multiple` | 3.25 | 1.11 | 1.09 | 1.07 |
| `LIST replace last element` | 3.33 | 1.04 | 1.58 | 0.98 |
| `LIST replace middle el with multiple` | 3.28 | 1.11 | 1.07 | 1.04 |
| `LIST replace middle element` | 3.55 | 1.05 | 1.53 | 0.98 |
| `LIST replace range` | 0.61 | 0.44 | 0.38 | 0.4 |
| `LIST reverse core` | 3.97 | 0.99 | 1.04 | 0.2 |
| `LIST reverse lappend` | 19.33 | 38.53 | 49.25 | 48.17 |
| `LIST small, early range` | 0.15 | 0.26 | 0.27 | 0.26 |
| `LIST small, late range` | 0.12 | 0.26 | 0.27 | 0.26 |
| `LIST sort` | 40.51 | 33.54 | 37.61 | 37.65 |
| `LIST sorted search, first item` | 0.34 | 0.26 | 0.28 | 0.26 |
| `LIST sorted search, last item` | 0.29 | 0.27 | 0.29 | 0.28 |
| `LIST sorted search, middle item` | 0.25 | 0.27 | 0.27 | 0.27 |
| `LIST sorted search, non-item` | 0.26 | 0.26 | 0.28 | 0.27 |
| `LIST sorted search, typed item` | 0.14 | 0.26 | 0.27 | 0.26 |
| `LIST typed sort` | 19.16 | 21.31 | 17.46 | 17.54 |
| `LOOP for (to 1000)` | 2.43 | 26.13 | 31.65 | 31.65 |
| `LOOP for, iterate list` | 8.47 | 33.84 | 43.77 | 42.42 |
| `LOOP for, iterate string` | 21.39 | 51.5 | 58.7 | 56.89 |
| `LOOP foreach, iterate list` | 2.20 | 11.7 | 13.98 | 14.08 |
| `LOOP foreach, iterate string` | 14.91 | 22.16 | 31.17 | 28.07 |
| `LOOP while (to 1000)` | 2.51 | 26.96 | 31.57 | 30.92 |
| `LOOP while 1 (to 1000)` | 1.49 | 27.86 | 30.27 | 31.22 |
| `MAP ([chars])-case regsub` | 0.49 | 4.88 | 2.24 | 5.49 |
| `MAP regsub -nocase, no match` | 14.36 | 36.98 | 35.27 | 44.31 |
| `MAP regsub 1 val` | 14.24 | 9.2 | 9.88 | 9.75 |
| `MAP regsub 1 val -nocase` | 14.50 | 23.88 | 22.45 | 26.03 |
| `MAP regsub 2 val` | 40.44 | 21.64 | 23.37 | 22.51 |
| `MAP regsub 2 val -nocase` | 40.76 | 46.12 | 45.11 | 53.3 |
| `MAP regsub 3 val` | 55.06 | 30.94 | 32.62 | 31.89 |
| `MAP regsub 3 val -nocase` | 54.86 | 63.17 | 63.97 | 76.33 |
| `MAP regsub 4 val` | 69.36 | 39.6 | 41.24 | 40.62 |
| `MAP regsub 4 val -nocase` | 69.24 | 80.96 | 81.34 | 98.16 |
| `MAP regsub short` | 0.47 | 0.46 | 0.54 | 0.54 |
| `MAP regsub, no match` | 14.37 | 11.12 | 11.15 | 11.11 |
| `MAP string -nocase, no match` | 9.06 | 44.13 | 41.75 | 55.33 |
| `MAP string 1 val` | 6.83 | 9.0 | 9.78 | 9.41 |
| `MAP string 1 val -nocase` | 7.05 | 22.73 | 23.85 | 26.04 |
| `MAP string 2 val` | 12.49 | 27.05 | 28.65 | 27.27 |
| `MAP string 2 val -nocase` | 13.62 | 44.19 | 43.48 | 54.68 |
| `MAP string 3 val` | 13.09 | 31.18 | 34.05 | 32.07 |
| `MAP string 3 val -nocase` | 14.84 | 54.47 | 54.33 | 67.16 |
| `MAP string 4 val` | 18.44 | 36.2 | 40.75 | 38.09 |
| `MAP string 4 val -nocase` | 19.94 | 65.63 | 67.0 | 83.9 |
| `MAP string short` | 0.20 | 0.37 | 0.44 | 0.42 |
| `MAP string, no match` | 8.58 | 22.35 | 23.28 | 23.23 |
| `MAP |-case regsub` | 0.40 | 1.83 | 2.21 | 2.07 |
| `MAP |-case strmap` | 0.18 | 0.39 | 0.5 | 0.41 |
| `MATRIX mult 5x5` | 5.48 | 11.57 | 12.71 | 12.37 |
| `MATRIX mult 10x10` | 36.89 | 69.48 | 78.23 | 74.48 |
| `MATRIX mult 15x15` | 109.84 | 213.32 | 240.88 | 229.34 |
| `MATRIX transposition-1` | 30.87 | 63.81 | 78.2 | 74.58 |
| `MTHD array stored proc call` | 0.11 | 0.2 | 0.22 | 0.2 |
| `MTHD call absolute` | 0.11 | 0.39 | 0.44 | 0.41 |
| `MTHD call relative` | 0.11 | 0.44 | 0.48 | 0.45 |
| `MTHD direct ns proc call` | 0.06 | 0.14 | 0.14 | 0.15 |
| `MTHD imported ns proc call` | 0.06 | 0.16 | 0.16 | 0.16 |
| `MTHD indirect proc eval` | 0.23 | 0.38 | 0.47 | 0.43 |
| `MTHD indirect proc eval #2` | 0.18 | 0.39 | 0.45 | 0.43 |
| `MTHD inline call` | 0.02 | 0.06 | 0.07 | 0.06 |
| `MTHD interp alias proc call` | 0.15 | 0.23 | 0.26 | 0.25 |
| `MTHD ns lookup call` | 1.30 | 0.97 | 1.13 | 1.07 |
| `MTHD switch method call` | 0.30 | 0.41 | 0.48 | 0.45 |
| `NS alternating` | 6.30 | 11.0 | 12.05 | 11.09 |
| `PROC do-nothing, no args` | 0.03 | 0.12 | 0.13 | 0.12 |
| `PROC do-nothing, one arg` | 0.04 | 0.13 | 0.13 | 0.13 |
| `PROC empty, no args` | 0.06 | 0.04 | 0.04 | 0.04 |
| `PROC empty, use args` | 0.07 | 0.04 | 0.04 | 0.04 |
| `PROC explicit return` | 0.04 | 0.13 | 0.14 | 0.13 |
| `PROC explicit return (2)` | 0.04 | 0.13 | 0.13 | 0.13 |
| `PROC explicit return (3)` | 0.04 | 0.13 | 0.13 | 0.13 |
| `PROC heavily commented` | 0.04 | 0.13 | 0.13 | 0.13 |
| `PROC implicit return` | 0.06 | 0.14 | 0.15 | 0.14 |
| `PROC implicit return (2)` | 0.04 | 0.13 | 0.14 | 0.13 |
| `PROC implicit return (3)` | 0.04 | 0.13 | 0.13 | 0.13 |
| `PROC local links with global` | 7.26 | 5.79 | 6.84 | 6.16 |
| `PROC local links with upvar` | 7.12 | 5.63 | 8.29 | 6.02 |
| `PROC local links with variable` | 7.40 | 5.44 | 6.52 | 5.85 |
| `RE 1-char long-end` | 0.86 | 2.34 | 2.38 | 2.48 |
| `RE 1-char long-end catching` | 0.96 | 3.2 | 3.42 | 3.29 |
| `RE 1-char long-middle` | 0.69 | 1.34 | 1.39 | 1.37 |
| `RE 1-char long-middle catching` | 0.80 | 2.25 | 2.4 | 2.3 |
| `RE 1-char long-start` | 0.52 | 0.34 | 0.38 | 0.36 |
| `RE 1-char long-start catching` | 0.63 | 1.25 | 1.33 | 1.3 |
| `RE 1-char short` | 0.16 | 0.34 | 0.38 | 0.36 |
| `RE 1-char short catching` | 0.27 | 1.25 | 1.31 | 1.28 |
| `RE basic` | 0.24 | 0.3 | 0.33 | 0.33 |
| `RE basic catching` | 0.34 | 1.42 | 1.49 | 1.52 |
| `RE c-comment long` | 9.63 | 2.48 | 2.57 | 2.51 |
| `RE c-comment long catching` | 10.02 | 7.37 | 7.75 | 7.56 |
| `RE c-comment long nomatch` | 1.48 | 4.47 | 4.32 | 4.31 |
| `RE c-comment long nomatch catching` | 1.56 | 4.37 | 4.4 | 4.39 |
| `RE c-comment long pmatch` | 13.30 | 4.63 | 4.77 | 4.7 |
| `RE c-comment long pmatch catching` | 14.01 | 4.71 | 4.85 | 4.76 |
| `RE c-comment many *s` | 21.10 | 4.96 | 4.86 | 4.76 |
| `RE c-comment many *s catching` | 22.33 | 13.95 | 14.42 | 14.18 |
| `RE c-comment nomatch` | 0.18 | 0.35 | 0.39 | 0.37 |
| `RE c-comment nomatch catching` | 0.18 | 0.43 | 0.46 | 0.46 |
| `RE c-comment simple` | 10.31 | 0.62 | 0.68 | 0.7 |
| `RE c-comment simple catching` | 10.44 | 2.41 | 2.62 | 2.69 |
| `RE count all matches` | 0.43 | 2.16 | 2.53 | 2.47 |
| `RE extract all matches` | 0.45 | 2.5 | 2.88 | 2.84 |
| `RE ini file` | 52.65 | 3938.76 | 3925.26 | 3960.45 |
| `RE ini file ng` | 25.08 | 25.49 | 25.64 | 25.8 |
| `RE literal regexp` | 1.32 | 0.45 | 0.5 | 0.49 |
| `RE n-char long-end` | 1.28 | 2.36 | 2.4 | 2.51 |
| `RE n-char long-end catching` | 1.38 | 3.42 | 3.49 | 3.54 |
| `RE n-char long-middle` | 1.11 | 1.36 | 1.4 | 1.46 |
| `RE n-char long-middle catching` | 1.23 | 2.42 | 2.5 | 2.54 |
| `RE n-char long-start` | 0.94 | 0.35 | 0.4 | 0.4 |
| `RE n-char long-start catching` | 1.05 | 1.41 | 1.51 | 1.53 |
| `RE n-char short` | 0.27 | 0.35 | 0.39 | 0.4 |
| `RE n-char short catching` | 0.38 | 1.36 | 1.51 | 1.48 |
| `RE static anchored match` | 0.24 | 0.14 | 0.14 | 0.14 |
| `RE static anchored match dot` | 0.21 | 0.14 | 0.15 | 0.15 |
| `RE static anchored nomatch` | 0.20 | 0.14 | 0.15 | 0.15 |
| `RE static anchored nomatch dot` | 0.20 | 0.14 | 0.14 | 0.14 |
| `RE static l-anchored match` | 0.19 | 0.14 | 0.15 | 0.14 |
| `RE static l-anchored nomatch` | 0.20 | 0.14 | 0.14 | 0.14 |
| `RE static long match` | 0.82 | 0.52 | 0.49 | 0.47 |
| `RE static long nomatch` | 0.99 | 0.75 | 0.66 | 0.65 |
| `RE static r-anchored match` | 0.19 | 0.15 | 0.15 | 0.15 |
| `RE static r-anchored nomatch` | 0.16 | 0.16 | 0.16 | 0.16 |
| `RE static short match` | 0.18 | 0.15 | 0.15 | 0.15 |
| `RE static short nomatch` | 0.15 | 0.14 | 0.15 | 0.15 |
| `RE var ***= directive match` | 0.40 | 0.36 | 0.35 | 0.34 |
| `RE var ***= directive nomatch` | 0.38 | 0.36 | 0.35 | 0.34 |
| `RE var . match` | 0.29 | 0.22 | 0.24 | 0.23 |
| `RE var [0-9] match` | 0.26 | 0.54 | 0.6 | 0.58 |
| `RE var \d match` | 0.25 | 0.54 | 0.6 | 0.58 |
| `RE var ^$ nomatch` | 3.22 | 0.21 | 0.23 | 0.22 |
| `RE var backtrack case` | 1.43 | 0.77 | 0.82 | 0.8 |
| `RE var-based regexp` | 1.36 | 0.49 | 0.53 | 0.52 |
| `READ 595K, cat` | 2955.71 | 5312.57 | 7439.54 | 4130.49 |
| `READ 595K, gets` | 1328.77 | 3640.05 | 4692.84 | 2630.91 |
| `READ 595K, glob-grep match` | 1758.09 | 4614.14 | 5924.3 | 3699.3 |
| `READ 595K, glob-grep nomatch` | 3281.00 | 4592.86 | 5883.82 | 3677.5 |
| `READ 595K, read` | 289.67 | 712.27 | 973.64 | 325.99 |
| `READ 595K, read & size` | 1935.32 | 714.75 | 968.37 | 331.32 |
| `READ 595K, read dyn buf` | 291.81 | 717.12 | 969.98 | 330.14 |
| `READ 595K, read small buf` | 371.09 | 30981.23 | 33641.42 | 29243.14 |
| `READ 3050b, cat` | 44.50 | 52.11 | 60.96 | 47.07 |
| `READ 3050b, gets` | 22.31 | 31.51 | 35.3 | 26.38 |
| `READ 3050b, glob-grep match` | 25.94 | 39.42 | 43.69 | 32.16 |
| `READ 3050b, glob-grep nomatch` | 34.13 | 39.09 | 43.61 | 31.9 |
| `READ 3050b, read` | 18.57 | 16.67 | 17.73 | 14.74 |
| `READ 3050b, read & size` | 24.85 | 17.76 | 18.99 | 15.91 |
| `READ 3050b, read dyn buf` | 18.89 | 18.7 | 19.88 | 15.92 |
| `READ 3050b, read small buf` | 18.72 | 163.33 | 169.41 | 160.44 |
| `READ bin 595K, cat` | 2585.95 | 2879.95 | 4860.49 | 3883.42 |
| `READ bin 595K, gets` | 956.54 | 1844.39 | 2449.98 | 1955.15 |
| `READ bin 595K, glob-grep match` | 1442.49 | 2260.86 | 3221.0 | 3309.77 |
| `READ bin 595K, glob-grep nomatch` | 2966.89 | 2122.96 | 3433.9 | 3773.7 |
| `READ bin 595K, read` | 46.09 | 119.57 | 130.28 | 116.66 |
| `READ bin 595K, read & size` | 1275.50 | 119.4 | 131.99 | 117.69 |
| `READ bin 595K, read dyn buf` | 54.12 | 118.96 | 128.42 | 120.06 |
| `READ bin 595K, read small buf` | 44.47 | 27220.0 | 29286.08 | 27401.46 |
| `READ bin 3050b, cat` | 44.07 | 40.63 | 51.94 | 46.52 |
| `READ bin 3050b, gets` | 21.44 | 22.56 | 26.8 | 23.26 |
| `READ bin 3050b, glob-grep match` | 23.11 | 30.31 | 33.03 | 30.74 |
| `READ bin 3050b, glob-grep nomatch` | 30.76 | 30.43 | 32.42 | 30.82 |
| `READ bin 3050b, read` | 18.01 | 13.99 | 15.31 | 14.86 |
| `READ bin 3050b, read & size` | 24.48 | 15.18 | 16.74 | 16.35 |
| `READ bin 3050b, read dyn buf` | 17.94 | 14.97 | 15.32 | 15.39 |
| `READ bin 3050b, read small buf` | 17.63 | 150.35 | 156.31 | 159.14 |
| `SPLIT iter, 4000 uchars` | 61.71 | 89.88 | 118.84 | 119.11 |
| `SPLIT iter, 4010 chars` | 59.09 | 90.75 | 117.48 | 117.04 |
| `SPLIT iter, rand 100 c` | 1.74 | 6.69 | 7.18 | 6.72 |
| `SPLIT iter, rand 1000 c` | 18.40 | 38.89 | 47.03 | 45.86 |
| `SPLIT iter, rand 10000 c` | 226.46 | 313.88 | 369.35 | 369.89 |
| `SPLIT on 'c', 4000 uchars` | 5.68 | 6.21 | 6.52 | 6.37 |
| `SPLIT on 'c', 4010 chars` | 5.18 | 6.07 | 6.35 | 6.25 |
| `SPLIT on 'cz', 4000 uchars` | 7.55 | 20.81 | 22.99 | 22.2 |
| `SPLIT on 'cz', 4010 chars` | 7.00 | 20.13 | 20.93 | 20.41 |
| `SPLIT on 'cû', 4000 uchars` | 27.97 | 23.97 | 24.53 | 22.51 |
| `SPLIT on 'cû', 4010 chars` | 21.65 | 17.66 | 17.71 | 16.49 |
| `SPLIT, 4000 uchars` | 29.45 | 35.22 | 52.68 | 56.55 |
| `SPLIT, 4010 chars` | 24.69 | 35.88 | 52.09 | 54.25 |
| `SPLIT, rand 100 c` | 0.93 | 5.26 | 5.44 | 5.11 |
| `SPLIT, rand 1000 c` | 9.66 | 25.03 | 30.61 | 30.22 |
| `SPLIT, rand 10000 c` | 138.66 | 175.33 | 205.78 | 212.69 |
| `STR append` | 0.63 | 0.6 | 0.84 | 0.85 |
| `STR append (1KB + 1KB)` | 0.47 | 0.39 | 0.41 | 0.42 |
| `STR append (1MB + (1b+1K+1b)*100)` | 159.76 | 63.26 | 29.27 | 31.02 |
| `STR append (1MB + 1KB)` | 131.01 | 52.35 | 19.95 | 22.08 |
| `STR append (1MB + 1KB*20)` | 146.24 | 55.67 | 21.2 | 23.01 |
| `STR append (1MB + 1KB*1000)` | 245.86 | 106.81 | 115.7 | 117.9 |
| `STR append (1MB + 1MB*3)` | 415.95 | 113.21 | 105.11 | 111.09 |
| `STR append (1MB + 1MB*5)` | 2104.03 | 429.01 | 125.0 | 135.64 |
| `STR append (1MB + 2b*1000)` | 102.45 | 89.0 | 68.23 | 70.93 |
| `STR append (10KB + 1KB)` | 2.44 | 0.65 | 0.67 | 0.67 |
| `STR first (failure)` | 7.11 | 1.72 | 1.7 | 1.7 |
| `STR first (failure) utf` | 4.33 | 1.68 | 1.69 | 1.69 |
| `STR first (success)` | 0.15 | 0.19 | 0.2 | 0.2 |
| `STR first (success) utf` | 0.16 | 0.19 | 0.2 | 0.2 |
| `STR first (total failure)` | 7.10 | 1.53 | 1.48 | 1.48 |
| `STR first (total failure) utf` | 8.14 | 1.53 | 1.48 | 1.48 |
| `STR index 0` | 0.08 | 0.21 | 0.22 | 0.22 |
| `STR index 100` | 0.08 | 0.21 | 0.22 | 0.22 |
| `STR index 500` | 0.08 | 0.21 | 0.22 | 0.22 |
| `STR info locals match` | 10.24 | 9.41 | 10.06 | 10.19 |
| `STR last (failure)` | 7.10 | 1.72 | 1.96 | 1.95 |
| `STR last (success)` | 0.10 | 0.19 | 0.2 | 0.2 |
| `STR last (total failure)` | 7.10 | 1.49 | 1.72 | 1.72 |
| `STR length (==4010)` | 0.05 | 0.17 | 0.17 | 0.17 |
| `STR length growing (1000)` | 15.32 | 27.63 | 37.54 | 38.52 |
| `STR length growing uc (1000)` | 15.78 | 27.9 | 36.63 | 37.6 |
| `STR length of a LIST` | 11.81 | 0.16 | 0.17 | 0.17 |
| `STR length static str` | 0.06 | 0.13 | 0.13 | 0.13 |
| `STR match, complex (failure)` | 12.30 | 2.25 | 2.12 | 2.05 |
| `STR match, complex (success early)` | 0.18 | 0.2 | 0.21 | 0.2 |
| `STR match, complex (success late)` | 13.03 | 2.63 | 2.76 | 2.63 |
| `STR match, complex (total failure)` | 11.57 | 2.01 | 1.49 | 1.53 |
| `STR match, exact (failure)` | 0.05 | 0.14 | 0.15 | 0.15 |
| `STR match, exact (success)` | 0.08 | 0.14 | 0.14 | 0.14 |
| `STR match, exact -nocase (failure)` | 0.07 | 0.14 | 0.14 | 0.14 |
| `STR match, exact -nocase (success)` | 0.09 | 0.18 | 0.18 | 0.2 |
| `STR match, recurse (fail backtrack)` | 0.80 | 17.14 | 0.86 | 10.62 |
| `STR match, recurse (fail bt1)` | 0.78 | 17.78 | 0.86 | 10.92 |
| `STR match, recurse (fail bt2)` | 0.77 | 17.29 | 0.86 | 10.7 |
| `STR match, recurse (fail ranchor)` | 11.58 | 3758.94 | 1.5 | 2381.28 |
| `STR match, recurse (success bt2)` | 1.64 | 1.94 | 1.74 | 1.73 |
| `STR match, recurse2 (fail)` | 12.30 | 3628.94 | 2.13 | 3678.02 |
| `STR match, recurse2 (success)` | 12.31 | 2.33 | 2.14 | 2.07 |
| `STR match, simple (failure)` | 0.06 | 0.15 | 0.15 | 0.15 |
| `STR match, simple (success)` | 0.06 | 0.15 | 0.15 | 0.15 |
| `STR range, index 100..200 of 4010` | 0.07 | 0.21 | 0.21 | 0.21 |
| `STR repeat, 4010 chars * 10` | 2.63 | 0.89 | 62.49 | 62.69 |
| `STR repeat, 4010 chars * 100` | 11.41 | 8.34 | 576.05 | 567.42 |
| `STR repeat, abcdefghij * 10` | 0.09 | 0.22 | 0.29 | 0.29 |
| `STR repeat, abcdefghij * 100` | 0.16 | 0.43 | 0.34 | 0.33 |
| `STR repeat, abcdefghij * 1000` | 1.70 | 2.45 | 0.5 | 0.48 |
| `STR replace, equal replacement` | 0.36 | 0.37 | 0.5 | 0.49 |
| `STR replace, longer replacement` | 0.33 | 0.37 | 0.49 | 0.5 |
| `STR replace, no replacement` | 0.39 | 0.34 | 0.47 | 0.46 |
| `STR reverse core, 10 c` | 0.09 | 0.28 | 0.3 | 0.28 |
| `STR reverse core, 10 uc` | 0.09 | 0.28 | 0.3 | 0.28 |
| `STR reverse core, 100 c` | 0.23 | 0.34 | 0.33 | 0.31 |
| `STR reverse core, 100 uc` | 0.23 | 0.33 | 0.33 | 0.31 |
| `STR reverse core, 400 c` | 0.69 | 0.45 | 0.43 | 0.41 |
| `STR reverse core, 400 uc` | 0.72 | 0.45 | 0.44 | 0.41 |
| `STR reverse iter/append, 10 c` | 0.45 | 0.85 | 0.98 | 1.01 |
| `STR reverse iter/append, 10 uc` | 0.46 | 0.85 | 0.98 | 1.02 |
| `STR reverse iter/append, 100 c` | 4.14 | 5.88 | 6.95 | 6.9 |
| `STR reverse iter/append, 100 uc` | 10.89 | 5.98 | 7.09 | 7.06 |
| `STR reverse iter/append, 400 c` | 14.11 | 22.4 | 26.55 | 26.31 |
| `STR reverse iter/append, 400 uc` | 18.50 | 23.63 | 27.59 | 26.81 |
| `STR reverse iter/set, 10 c` | 0.54 | 1.03 | 1.38 | 1.44 |
| `STR reverse iter/set, 10 uc` | 0.54 | 1.03 | 1.37 | 1.45 |
| `STR reverse iter/set, 100 c` | 5.45 | 8.82 | 12.64 | 11.94 |
| `STR reverse iter/set, 100 uc` | 11.97 | 8.92 | 12.57 | 12.2 |
| `STR reverse iter/set, 400 c` | 25.89 | 35.42 | 51.15 | 47.32 |
| `STR reverse iter/set, 400 uc` | 32.21 | 34.61 | 49.89 | 48.89 |
| `STR reverse recursive, 10 c` | 0.98 | 2.36 | 2.59 | 2.67 |
| `STR reverse recursive, 10 uc` | 0.99 | 2.36 | 2.6 | 2.58 |
| `STR reverse recursive, 100 c` | 11.85 | 21.65 | 24.26 | 23.97 |
| `STR reverse recursive, 100 uc` | 12.25 | 21.73 | 24.42 | 24.17 |
| `STR reverse recursive, 400 c` | 73.22 | 92.76 | 107.26 | 106.79 |
| `STR reverse recursive, 400 uc` | 87.83 | 93.31 | 107.76 | 107.66 |
| `STR str $a eq $b` | 0.21 | 0.29 | 0.31 | 0.31 |
| `STR str $a eq $b (same obj)` | 0.20 | 0.28 | 0.3 | 0.3 |
| `STR str $a equal ""` | 0.14 | 0.22 | 0.23 | 0.2 |
| `STR str $a ne $b` | 0.21 | 0.31 | 0.34 | 0.34 |
| `STR str $a ne $b (same obj)` | 0.20 | 0.27 | 0.28 | 0.28 |
| `STR str num == ""` | 0.28 | 0.22 | 0.25 | 0.2 |
| `STR strcmp bin long eq` | 3.78 | 1.8 | 1.83 | 1.83 |
| `STR strcmp bin long neq` | 3.54 | 1.82 | 1.84 | 1.86 |
| `STR strcmp bin long neqS` | 2.15 | 0.77 | 0.79 | 0.8 |
| `STR strcmp bin short eq` | 0.32 | 0.5 | 0.53 | 0.51 |
| `STR streq bin long eq` | 3.73 | 1.85 | 1.88 | 1.88 |
| `STR streq bin long neq` | 3.46 | 1.85 | 1.89 | 1.88 |
| `STR streq bin long neqS` | 2.20 | 0.77 | 0.8 | 0.78 |
| `STR streq bin short eq` | 0.31 | 0.54 | 0.57 | 0.56 |
| `STR string compare` | 0.13 | 0.32 | 0.32 | 0.32 |
| `STR string compare ""` | 0.22 | 0.26 | 0.28 | 0.28 |
| `STR string compare long` | 5.42 | 0.81 | 0.76 | 0.76 |
| `STR string compare long (same obj)` | 0.12 | 0.25 | 0.26 | 0.26 |
| `STR string compare mixed long` | 5.70 | 10.65 | 2.93 | 2.93 |
| `STR string compare uni long` | 6.14 | 5.47 | 5.48 | 5.49 |
| `STR string equal ""` | 0.18 | 0.24 | 0.25 | 0.23 |
| `STR string equal long (!= len)` | 0.93 | 0.84 | 2.93 | 2.93 |
| `STR string equal long (== len)` | 0.67 | 0.78 | 0.81 | 0.81 |
| `STR string equal long (same obj)` | 0.64 | 0.29 | 0.3 | 0.31 |
| `STR string equal mixed long` | 0.66 | 0.76 | 0.78 | 0.79 |
| `STR string equal uni long` | 0.74 | 1.2 | 2.05 | 2.05 |
| `STR/LIST length, obj shimmer` | 23.58 | 47.41 | 44.72 | 45.44 |
| `SWITCH 1st true` | 0.06 | 0.18 | 0.18 | 0.18 |
| `SWITCH 2nd true` | 0.07 | 0.18 | 0.18 | 0.18 |
| `SWITCH 9th true` | 0.12 | 0.18 | 0.18 | 0.18 |
| `SWITCH default true` | 0.11 | 0.18 | 0.18 | 0.17 |
| `UNSET catch var !exist` | 0.21 | 1.44 | 1.65 | 1.65 |
| `UNSET catch var exists` | 0.12 | 0.15 | 0.16 | 0.16 |
| `UNSET info check var !exist` | 0.04 | 0.15 | 0.15 | 0.15 |
| `UNSET info check var exists` | 0.07 | 0.15 | 0.15 | 0.15 |
| `UNSET nocomplain var !exist` | 0.06 | 0.15 | 0.14 | 0.14 |
| `UNSET nocomplain var exists` | 0.07 | 0.14 | 0.14 | 0.14 |
| `UNSET var exists` | 0.06 | 0.14 | 0.14 | 0.14 |
| `VAR 'array set' of 100 elems` | 8.77 | 3.65 | 4.16 | 4.15 |
| `VAR 100 'set's in array` | 1.72 | 1.72 | 1.84 | 1.86 |
| `VAR access global` | 0.09 | 0.21 | 0.22 | 0.22 |
| `VAR access local proc arg` | 0.08 | 0.16 | 0.17 | 0.17 |
| `VAR access locally set` | 0.06 | 0.16 | 0.17 | 0.17 |
| `VAR access upvar` | 0.11 | 0.22 | 0.23 | 0.23 |
| `VAR incr global var 1000x` | 56.87 | 56.51 | 62.22 | 62.52 |
| `VAR incr local var 1000x` | 56.64 | 51.73 | 57.12 | 59.04 |
| `VAR incr upvar var 1000x` | 51.17 | 57.14 | 62.31 | 63.86 |
| `VAR mset` | 0.21 | 0.23 | 0.26 | 0.25 |
| `VAR mset (foreach)` | 0.10 | 0.22 | 0.23 | 0.23 |
| `VAR ref absolute` | 6.17 | 12.21 | 12.78 | 12.6 |
| `VAR ref local` | 0.08 | 1.15 | 1.39 | 1.37 |
| `VAR ref variable` | 0.70 | 1.34 | 1.56 | 1.57 |
| `VAR set array element` | 0.08 | 0.18 | 0.19 | 0.19 |
| `VAR set scalar` | 0.04 | 0.14 | 0.14 | 0.14 |
| `WORDCOUNT wc1` | 30.74 | 61.7 | 70.66 | 69.5 |
| `WORDCOUNT wc2` | 7.84 | 20.18 | 20.55 | 20.01 |
| `WORDCOUNT wc3` | 8.66 | 18.86 | 18.87 | 18.32 |

</details>

## Windows, x86-64

To come.
