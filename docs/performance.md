# Performance

The numbers on this page come from [tclbench](https://github.com/tcltk/tclbench), the benchmark suite of the Tcl core. It has 36 files of benchmarks for strings, lists, dicts, expressions, procs, regular expressions, files, and more. `tools/tclbench.tcl` runs each benchmark in ztcl and in tclsh 8.6.16, 9.0.5, and 9.1.0, and keeps the result of each one. A benchmark gets a time only when ztcl gives the same result as tclsh 9.1.0. The page lists the other benchmarks by name.

Each ratio is the time of tclsh divided by the time of ztcl. Above 1, ztcl is faster. A ratio for many benchmarks is the geometric mean of their ratios.

## The machines

| Machine | Same result | Against 8.6.16 | Against 9.0.5 | Against 9.1.0 |
|---|---:|---:|---:|---:|
| Raspberry Pi 5, Linux, arm64 | 474 of 516 | 1.26 | 1.28 | 1.33 |
| Intel Core i7-6700K, Linux, x86-64 | To come | | | |
| Apple silicon, macOS, arm64 | To come | | | |
| Windows, x86-64 | To come | | | |

The Raspberry Pi 5 is the only machine with numbers now. The other machines get a section of their own when their runs are done.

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

## Apple silicon, macOS, arm64

To come.

## Windows, x86-64

To come.
