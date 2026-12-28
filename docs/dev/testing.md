# Testing and benchmarks

Run each command under a memory cap. On Linux with systemd:

```sh
systemd-run --user --scope -q -p MemoryMax=4G -p MemorySwapMax=0 -- <command>
```

## Unit tests

```sh
zig build test
```

The unit tests of `src/ztcl.zig` are one test binary. Its test runner, `tools/build/test_runner.zig`, splits the tests into shards, and `zig build test` runs one process for each shard at the same time. The count of shards is the count of cores less 1, at most 8: the build runner runs one step less than the count of cores at a time. `-Dtest-shards=N` sets it, and `-Dtest-unit=false` leaves the unit tests out of `zig build test`: the Windows job of CI runs them in 30 steps of its own with `zig build test-bin`, so each runs once. The runner puts each test on a shard by its cost: the table `slow` in the runner has the time of each test that runs more than 1 s in a Debug build. Add a test with a long run to the table, or make the test shorter.

A file with std code only and long tests, such as `src/vm/pgp.zig`, is the root of its own test binary in `build.zig`. A change of the interpreter does not build or run that binary again.

`zig build test-bin` installs the binary of the unit tests as `zig-out/bin/ztcl-unit`. With no argument it runs each test. `--shard=K/N` runs shard K of N.

A test with files uses a folder `.zig-cache/ztcl-NAME`. `testkit.own` adds the pid of the test program to the name. In a worktree of `./dev start`, `.zig-cache` is a link to the shared cache. So a test with a root folder uses `.zig-cache` as its root and `testkit.ownIn` for its paths: a root of `.` does not reach through the link. A test in host mode compares the paths of `file normalize`, which resolves the link.

### Tests in Tcl

A test that runs a script and compares its result or its error is a case in a file of `tests/unit/`. The test host `ztcl-tcl-tests` (`src/testhost.zig`) runs these files on a thread for each core, and `zig build test` runs it. The host reads the files at run time, so a change of a case needs no build: `zig build test-bin` installs the host, and `zig-out/bin/ztcl-tcl-tests tests/unit/lists.tcl` runs one file. `tools/suite/unit-tclsh.tcl` runs the same cases in tclsh 8.6. [Tests in Tcl](tests-in-tcl.md) has the format of a case, the tests that moved from Zig, and the plan for the Zig tests that stay.

Write a new test of a script as a case in `tests/unit/`. Write a test in Zig when it checks the API of an embedder, a limit or the memory, the JIT, or code with no interpreter.

## The Tcl suite

The test files of the Tcl source measure compatibility. The repository has no copy of them. `tools/fetch/fetch-tcl.tcl` downloads a release into the ignored folder `.tcl-src/`.

```sh
zig build
tools/suite.sh                        # the 37 core files of core-8-6-16
tools/suite.sh -a                     # all 152 files
tools/suite.sh -t <tag>               # another Tcl release
tools/suite.sh -s <tcl source>/tests  # a local folder
tools/suite.sh set.test expr.test     # some files
```

`tools/suite/tcltest.tcl` is a small stand-in for the `tcltest` package. It evaluates the constraints in the three forms of `tcltest`, and it checks `-output`, `-errorOutput`, and the `exact`, `glob`, `regexp`, and custom match modes. A failed cleanup is a failure. A test with a false constraint counts as skipped, and the log records the constraint. `tools/suite/tcltest-end.tcl` prints the counts after each file.

`tools/suite/suite-count.tcl` counts the tests of a file with a real `tclsh`, in a safe interpreter. `tools/suite/suite-scope.tsv` has the count and the scope of each file.

`ztcl --test-commands` adds the test commands of `src/cli/testcmds.zig`: `testregexp`, `testevalex`, `memory`, and the `testexpr` commands. In a build with the C API (`-Dcext=true`) it adds the commands of `src/cli/testcmds_capi.zig` too, and the program has the name `tcltest` of main.test. Each one calls real ztcl code. The library, the `ztcl` program without the option, and the WebAssembly build do not have them. `./dev suite run` gives the option to the Debug `ztcl` program of `zig build -Dcext=true`, so the Tcl 9.1 suite and jit-diff use one program. `zig build suite-runner` builds `zig-out/bin/ztcl-suite`, the same program with the commands on at all times, for a run on another system (docs/android.md).

`tools/suite.sh` gives each test file a fresh root folder with a copy of the support scripts of the Tcl tests, and it deletes that folder after the file. It turns on each capability: `package`, `interp`, `clock`, `channels`, `file`, `event`, `socket`, and `exec`. The suite stays offline and inside the root folder:

- `socket` has the `loopback` policy.
- `exec` runs only the programs of a fixed list (`cat`, `echo`, `sh`, `sleep`, and others), with the root folder as the working folder, an environment of `PATH`, `HOME`, and `LANG` only, and a time limit of 120 seconds.
- The `tclsh` of the tests is the script `ztclsh` in the root folder. It runs the same runner with `--tclsh`, and with `--library /usr/lib/tcl8.6` for the encoding files. `exec` runs it from the list `--exec-allow-root /ztclsh`, the list of files below the root.
- A test file has a time limit of 20 minutes. Some files wait on timers: `main.test` and `socket.test` use some minutes each.

To make the table, run the suite with both runners:

```sh
tools/suite.sh -a -o plain.tsv
tools/suite.sh -a -r zig-out/bin/ztcl-suite -o full.tsv
./dev suite table full.tsv plain.tsv -out docs/dev/compatibility.md
```

[Compatibility](compatibility.md) has the table for all 152 files. A test that did not run counts as blocked. It does not count as a pass.

### The results of each test

`tools/suite.sh -p file` writes one line for each test: the file, pass, fail, or skip, the name, and a detail. The detail of a skip is its constraint. The detail of a failure is `code G/W: got | want: result`, with G the return code of the body and W the expected codes, or the error of the setup or the cleanup. `./dev suite pages -run` runs all files with the suite runner, without and with the JIT, and makes the files from the logs:

- [docs/dev/suite.md](suite.md): the totals, the buckets, the counts of each file, and each test that does not pass.
- `docs/dev/suite-tests.tsv`: one line for each test.
- `docs/dev/suite-counts.tsv`: the pass counts of each file with the suite of Tcl 8.6. No check runs that suite. The counts of the Tcl 9.1 suite are in `docs/dev/suite-counts-9.tsv`: the checks `suite-9.1-all` and `suite-9.1-jit` fail when a count drops below them, on each land and in the full run on GitHub.

`tools/suite/suite-buckets.tsv` puts each test that does not pass in one bucket: a bug in ztcl, a missing feature, a different message or -errorcode, Tcl internals, absent by design, another platform, or skipped by tclsh too. Regenerate the files in each PR that changes a count:

```sh
zig build -Dcext=true
./dev suite pages -run
```

### Results with Tcl 8.6.16 (`core-8-6-16`), the 37 core files

With the same stand-in, the commit before this work has 19 291 pass, 1 013 fail, and 525 skip.

| File | Pass | Fail | Skip |
|---|---|---|---|
| `set.test` | 61 | 2 | 1 |
| `incr.test` | 62 | 4 | 0 |
| `if.test` | 73 | 0 | 0 |
| `while.test` | 45 | 1 | 0 |
| `for.test` | 61 | 3 | 24 |
| `foreach.test` | 41 | 2 | 0 |
| `proc.test` | 26 | 3 | 9 |
| `uplevel.test` | 49 | 8 | 0 |
| `upvar.test` | 43 | 14 | 8 |
| `expr.test` | 14122 | 14 | 49 |
| `list.test` | 77 | 1 | 0 |
| `lindex.test` | 44 | 2 | 37 |
| `llength.test` | 6 | 0 | 0 |
| `lrange.test` | 32 | 0 | 2 |
| `linsert.test` | 28 | 0 | 0 |
| `lreplace.test` | 1787 | 0 | 0 |
| `lsearch.test` | 111 | 7 | 0 |
| `join.test` | 10 | 0 | 0 |
| `split.test` | 16 | 1 | 0 |
| `concat.test` | 9 | 0 | 0 |
| `append.test` | 42 | 3 | 0 |
| `string.test` | 620 | 4 | 10 |
| `format.test` | 255 | 2 | 9 |
| `switch.test` | 106 | 7 | 0 |
| `eval.test` | 11 | 1 | 0 |
| `parse.test` | 88 | 2 | 181 |
| `lmap.test` | 62 | 4 | 0 |
| `apply.test` | 33 | 5 | 4 |
| `rename.test` | 10 | 1 | 8 |
| `error.test` | 300 | 9 | 8 |
| `lset.test` | 0 | 0 | 89 |
| `namespace.test` | 235 | 75 | 3 |
| `regexp.test` | 240 | 1 | 3 |
| `binary.test` | 602 | 36 | 79 |
| `info.test` | 97 | 164 | 5 |
| `dict.test` | 311 | 29 | 2 |
| `scan.test` | 162 | 18 | 1 |
| **Total** | **19877** | **423** | **532** |

The largest groups of tests that still fail in scope: `info frame`, step traces, the bytecode tools (`tcl::unsupported::disassemble`), the slots and the rest of TclOO, and the details of `namespace`.

## Memory tests

| Command | What it checks |
|---|---|
| `tools/mem-flat.sh` | Each script of `tests/mem` holds a flat peak from N to 10 N passes. |
| `node tests/web/wasm-mem.mjs zig-out/lib/ztcl.wasm` | The same check on WebAssembly. `--browser <path>` runs it in Chromium or Firefox. `--stress` compares a run with a collection at each safe point. |
| `tools/suite.sh -g N` | The suite with a collection at each Nth safe point and allocation. A freed block is poisoned. |
| `tools/gc-fuzz.py -r <runner>` | Random programs with a collection at each safe point and allocation, compared with `--gc off`. |
| `zig build suite-runner -Dtcl-api=8.6 -Dgc-precise=true -Drunner-optimize=ReleaseSafe` | A `ztcl` program with the root rules of WebAssembly and safety checks, for the two commands above. |
| `tools/bench/kostya.tcl` | The outside programs against `tclsh`. The table is in [the JIT plan](jit.md#results-of-milestones-0-and-b). |
| `ztcl --allow file,channels,exec --tclsh tools/suite/diff-tclsh.tcl -r <runner> -t <tclsh>` | Generated scripts of the core commands with a compiled form, with nested commands as arguments, in loops at the top level, in procs, lambdas, coroutines, namespaces, procs with upvar, and bodies of uplevel, with traces that change the value, against `tclsh`. When `tclsh` has the package Thread, the cases also use `thread::send` and run bodies in a thread (`--thread auto`). The laws of the manual pages are cases too (method 5 of [fast-path-proofs.md](fast-path-proofs.md)), and `--no-inline` is a mode when the `ztcl` program has it, in the interpreter and the JIT (#1232). Each difference is reduced to a smallest case. The faults with an open issue are counted under it. The gate runs the 200 scripts of the seeds from 1 against `tclsh8.6` (the check `diff-tclsh`, at most 60 s), and skips the check on a machine with no `tclsh8.6`. |

`cmdMZ-6.6` compares wall-clock times of `timerate`. It fails with `-g 64` on a native `ztcl` program, because the stress mode slows each allocation. It passes without stress and with the precise runner at `-g 64`.

## JIT tests

| Command | What it checks |
|---|---|
| `zig build test` and `zig build test -Djit=false` | The unit tests with and without the JIT code. `src/jit/tests.zig` runs scripts in both modes and compares the output, the error, `errorInfo`, the steps, and the memory count. |
| `tools/jit/jit-diff.tcl` | Each script of `tests/jit/`, `tests/mem/`, and `bench/` in three modes (`--no-jit`, `--jit-threshold 0 --no-jit-tier2`, `--no-jit-tier2`) with `--gc off`: the output, the exit code, the steps, and the memory count. The interpreter output of `tests/jit/` equals the `.out` file from tclsh. Then the compute limit sweep of `tests/jit/sweep/`, and the native stack of 500 proc calls with the suite runner. `-x "--gc-stress 1"` adds the stress mode. |
| `tools/suite.sh -j` and `-n` | The suite with `--jit-threshold 0 --no-jit-tier2`, and with `--no-jit`. Each file has the pass count of the default run. |
| `tools/inline-diff.sh [runner]`, `tools/suite.sh -i`, and `zig build test -Dno-inline` | The inline forms against the plain path (#1241, [fast-path-proofs.md](fast-path-proofs.md)). `--no-inline` runs each command in its plain form. The tool runs each script of `tests/jit/` and `tests/mem/` with the inline forms on, off, and with the JIT at threshold 0, and compares the output and the errors. With `-i` the suite has the pass count of the default run in each file. With `-Dno-inline` the unit tests pass, except the tests that check the compiled forms themselves: `src/jit/tests.zig` and the test of the inline forms in `src/thread_tests.zig`. Use a ReleaseSafe `ztcl` program: a Debug `ztcl` program fails `depth.tcl` on the native stack. |
| `tools/bench/jit-perf.tcl --check off` and `--check jit` | The instruction counts of `puts hi` and `bench/` against `bench/jit-baseline.tsv` (at most 1 % above) and `bench/jit-gates.tsv`. |
| `tools/jit/jit-asm-golden.tcl --check` | The golden table of the assembler is the output of `zig cc` today. |
| `tools/gc-fuzz.py -r <runner> -j` | The collector fuzzer with the JIT at threshold 0 in the stress run. |
| `tools/bench/kostya.tcl --jit` | The outside programs with the JIT. |

## A test that never runs

Zig collects the tests of a file only when a test block of the test program reaches the file. A new file in `src/` needs a line `_ = @import("FILE.zig");` in the test block of `src/ztcl.zig`, or a test program of its own in `build.zig`. Without it, the file compiles, and its tests run nowhere.

`zig build test-names` writes the names of the tests of each program of `zig build test` to `zig-out/test-names/`, and `tools/build/dead-tests.tcl` compares them with each `test "NAME"` of `src/`. The check `dead-tests` of `./dev check` runs both. `tools/build/dead-tests.tsv` has the files whose tests need another system or a build option, each with its reason.

## The size report

`tools/bench/size-report.tcl` builds the `ztcl` program with `-Dbatteries=core`, with `full`, and with `full` and each module off. Each build uses `-Dstrip=true`. The size of a module is the full size minus the size without it. The row `table` is the rest: the module table and the small `package`. The script also builds `ztcl.wasm` with the modules and with `-Dbatteries=core`.

```sh
CAP tools/bench/size-report.tcl            # writes zig-out/size/size.md and size.tsv
CAP tools/bench/size-report.tcl --check    # fails above the budget
```

`--check` compares the numbers with `tools/bench/size-budget.tsv`, the rows of the size table of [the plan](stdlib.md#the-size-budget). It fails when the full `ztcl` program of x86-64 Linux is above 6,600,000 bytes, when a module is more than 10 % above its row, when `ztcl.wasm` with modules is above 1,600,000 bytes, or when the wasm build with no module is above 1 000 000 bytes. A PR that makes a module larger changes its row and gives the reason. `--plant BYTES` adds data to the test module `hello`, and the size workflow uses it to show that the check fails.

`--edge` builds the three edge runtimes and compares each one with its row `edge-TARGET` of `tools/bench/size-budget.tsv`. The row is a ceiling: `--edge --check` fails when a runtime is 1 byte larger. A change that makes a runtime larger on purpose changes the row in the same commit, with the reason in the note. The check `edge-size` of `./dev check`, the hourly gate, and the workflow `size.yml` run it.

The workflow `size.yml` runs the report on x86-64 Linux, arm64 macOS, and x86-64 Windows and puts the table in the summary of the job. The gate of the full size applies to x86-64 Linux only.

## Dependencies, sizes, and the start

`tools/bloat.tcl` checks the programs against the list `ci/bloat.txt`. It builds nothing.

```sh
tclsh tools/bloat.tcl deps                     # build.zig.zon and the C files in git
tclsh tools/bloat.tcl libs PROGRAM...          # the dynamic libraries of a program of Linux or macOS
tclsh tools/bloat.tcl size VERSION FILE...     # the files of a release, or of a dry run with VERSION main
tclsh tools/bloat.tcl start debug|release PROGRAM
```

- **`deps`:** each package has a row with its license, its source, and the file of the license text. Each C, C++, Objective-C, or assembly file in git matches a row.
- **`libs`:** each library that a program loads at its start has a row `lib load`. Each library that a program names, to open it later, has a row `lib load` or `lib open`. `tools/pe-imports.tcl` checks the DLLs of a Windows program.
- **`size`:** the budget of a file is the size of its row, which is the size in 1.0.0-beta.26, and the margin of 10 %. A file with no row fails. `ztcl.wasm` has its budget in `tools/bench/size-report.tcl`.
- **`start`:** the count of user instructions of one run of `ci/start.tcl`, which `perf stat` gives, is at most the count of the row and 10 %. The load of the machine does not change the count. On a machine with no counter, such as most CI runners, the check prints `skip`. The row `debug` is for a Debug build with `-Dcext=true`, and the row `release` is for the program of a release archive.

A failure names the row to add or to change. A change that raises a row gives the reason in its commit. A new package or library needs the approval of the owner first.

The check `bloat` of `./dev check` runs `deps`, `libs`, and `start debug`, and `tests/bloat.tcl`, which shows that each part fails on a wrong input. The release workflow runs `libs` and `size`, also in a dry run.

## The outside numbers

`tools/bench/bench-stdlib.tcl` compares ztcl with other runtimes on the benchmarks of [the plan](stdlib.md#performance-targets): JSON, HTTP, TLS, and SQLite. `bench/stdlib/` has the programs of each runtime and `fetch.sh`, which fetches the data files and the C parsers and checks a SHA-256 of each file. The repository has no copy of them.

```sh
CAP zig-out/bin/ztcl --allow file,channels,exec,socket,env,clock --tclsh tools/bench/bench-stdlib.tcl --only json,http,tls,sqlite --others-only
CAP zig-out/bin/ztcl --allow file,channels,exec,socket,env,clock --tclsh tools/bench/bench-stdlib.tcl --only json --check bench/stdlib/gates.tsv
```

- Each measure runs 5 times, and the table keeps the best run. A JSON number is MB/s of the input text. A program times its own work, so the start of a process and the read of the file are not in the number.
- The group `json-cpu` has the cycles and the instructions of user space for each byte of input of each ztcl JSON mode, from `perf stat`. Each count is a run of 20 operations less a run of 0 operations. A change of the cycles with the same instructions is a change of the code layout or of the machine. The rows are absent when `perf` is absent or cannot count.
- The script builds simdjson and yyjson with the C++ compiler of the system, the Go programs, the `sqlite3` package of `tclsh` from SQLite 3.54.0, and a Python environment with `orjson`, `pysimdjson`, and `uvicorn`. A runtime that is absent gives a row with the value `absent`.
- The HTTP tests run the server on one half of the cores and `wrk` or `h2load` on the other half, with `taskset`.
- `--check FILE` compares the ratio of ztcl to each other runtime with the minimum of each row of `bench/stdlib/gates.tsv`. `--dry-run` reads the last table and runs no program.
- The workflow `bench.yml` runs the harness each week and by hand, and keeps the TSV file as an artifact.

## Benchmarks

```sh
zig build bench                                 # the point procs and the metrics core
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl --tclsh <path to tclsh>  # the scripts in bench/
```

`--tclsh` selects the Tcl version. Give it more than once, as `--tclsh 8.6=PATH --tclsh 9.1=PATH`, for a column for each version. The thread scripts are left out; `tools/bench/bench-site.tcl` runs them. [Tcl 8.6 and Tcl 9](tcl9.md) has the results for both versions and the suite totals of Tcl 9.1.0.

Measured on an Intel Core i7-6700K (4.0 GHz, AVX2), one thread, `ReleaseFast`, 2026-11-23. Each time is the best of 11 runs of the whole process, in CPU milliseconds (user and system). The machine had other load, and CPU time stays stable under that load.

| Benchmark (`bench/`) | ztcl | tclsh 8.6.16 | tclsh 9.1.0 |
|---|---|---|---|
| `sum.tcl` (1 million `expr` and `incr`) | 20.2 | 58.3 | 57.8 |
| `fib.tcl` (fib 25, about 250 000 calls) | 14.4 | 50.8 | 49.4 |
| `nested.tcl` (1000 x 1000, `lappend`, `llength`) | 31.8 | 73.7 | 84.7 |
| `strbuild.tcl` (500 000 `append`) | 23.0 | 63.8 | 99.2 |
| `foreach.tcl` (10 passes over 100 000 items) | 16.2 | 33.2 | 38.6 |
| `dict.tcl` (200 000 `dict incr`, 200 000 `dict get`) | 22.8 | 48.6 | 58.5 |
| `dictgrow.tcl` (200 000 new keys, 200 000 `dict get`) | 61.4 | 104.9 | 144.2 |
| `readloop.tcl` (200 000 `llength` and `lindex` on a string) | 17.7 | 27.9 | 32.7 |

The table above is from the commit before the work on the 152 test files. A store to a cell that already has a value now writes only the payload, and a traced or linked cell goes to a cold path.

The work on the event loop, `socket`, `exec`, and TclOO changed the instruction counts of these eight scripts by less than 0.01 % (`perf stat -e instructions:u`, against the commit before that work). The times of the table stay valid.

The fuzzy skin proc (`zig build bench`), measured again on 2026-11-23 with other load on the machine:

| Points | Fast path | Slow path |
|---|---|---|
| 1 million, a third on the outer wall | 15.0 ns for each point | about 137 ns for each point |
| 1 million, all on the outer wall | 14.9 ns for each point | about 232 ns for each point |
| 10 million, all on the outer wall | 15.1 ns for each point (0.15 s) | about 231 ns for each point (2.3 s) |

The slow path uses the bytecode. The points of this benchmark are 0.04 mm apart. At a spacing of 0.5 mm the fast path uses about 15.9 ns for each point.

### Threads

```sh
zig-out/bin/ztcl --allow thread,event,package,clock bench/thread_pipe.tcl
tclsh bench/thread_pipe.tcl
```

Measured on an Intel Core i7-6700K (4 cores, 8 hardware threads, 4.0 GHz), `ReleaseFast`, 2026-11-24, against `tclsh` 8.6.16 with Thread 2.8.11. Each time is the best of 5 runs, in wall-clock milliseconds. Each script prints its own time. The runs of ztcl and `tclsh` alternated. The machine is shared: the runs started when the load average of one minute was 2.76, and it rose to 6.03 by the fifth round. The times of a shared machine vary from run to run, most for `thread_tsv.tcl`: in an earlier round at a load of 12 to 15, its times were 412 to 1357 ms. "Before" is ztcl before the two fixes below.

| Benchmark (`bench/`) | ztcl | ztcl before | tclsh 8.6.16 |
|---|---|---|---|
| `thread_map.tcl` (1 000 000 integers in 8 parts, a proc on each element) | 99 | 98 | 305 |
| `thread_pipe.tcl` (4 stages, 100 000 messages, `-eventmark 1000`) | 605 | 952 | 706 |
| `thread_tsv.tcl`, one element (8 threads, 100 000 `tsv::incr` each) | 1249 | 2285 | 2458 |
| `thread_tsv.tcl`, 8 elements | 1214 | 2284 | 3276 |
| `thread_tpool.tcl` (8 workers, 100 000 jobs in batches of 1000) | 466 | 807 | 639 |

The two results that were slower than `tclsh`, and their causes:

- `thread_pipe.tcl`: each `thread::send` made a `futexWake` system call, also when the target thread ran a script and was not in a wait. ztcl used less user time than `tclsh` (about 4.0 against 6.8 billion user cycles) and more system time. The event of a queue now counts its waiters, and a signal with no waiter makes no system call.
- `thread_tpool.tcl`: 70 % of the cycles were in the probe of the job table of the pool. `tpool::get` removes each job, and the remove of `AutoHashMap` leaves a tombstone, so each `tpool::post` probed past more tombstones. The table is now an `AutoArrayHashMap`, whose remove leaves no tombstone.

The times of `thread_tsv.tcl` also went down between the two builds. That change was not profiled.
