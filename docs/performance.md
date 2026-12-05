# Performance

## Against Tcl, Python, Go, and Zig

[bench/compare](../bench/compare/README.md) runs the same 14 tasks in ztcl, tclsh 8.6.16, Python 3.14, Go 1.26, and Zig 0.17.0. Each program is the code that a fluent user of the language writes with the standard library, and the outputs are equal byte for byte. Each time is the wall clock of the whole process in milliseconds, the median of 15 runs, so it includes the start of the runtime. The HTTP task gives requests for each second on one thread and one keep-alive connection. ztcl runs in its default mode, Tcl 9.1.

The host: an Intel Core i7-6700K (4 cores, 8 threads) with Linux 7.3, on 2026-11-29. The build is the tag `v1.0.0-beta.4` (commit `74a4cc7`), `ReleaseFast`. Other jobs shared the host. The load average was 1.3 to 5.2, and below 2.5 in most rounds, so some values have a wide spread. The charts (`docs/site/bench/`, light and dark) show the interquartile range and mark each value with a spread over 10 % of its median. `results.tsv` has the quartiles and the extremes. A run on an Apple M1 comes next, as a second data set.

```sh
zig build -Doptimize=ReleaseFast
bench/compare/quiet-run.sh --ztcl zig-out/bin/ztcl --tcl-deps DIR
```

Times are in milliseconds, and the HTTP server is in requests per second. "ztcl vs tclsh" is the time of tclsh divided by the time of ztcl, or the requests per second of ztcl divided by those of tclsh.

| Task | ztcl | tclsh | ztcl vs tclsh | Python | Go | Zig |
|---|---:|---:|---:|---:|---:|---:|
| base64, 16 MiB | 136 | 186 | **1.4×** | 81.0 | 40.1 | 25.3 |
| JSON, 25 MB | 268 | n/a | n/a | 543 | 412 | 152 |
| CSV, 1,000,000 rows | 1,915 | 20,090 | **10.5×** | 1,424 | 306 | 104 |
| Web log regex | 994 | 1,830 | **1.8×** | 231 | 271 | 19.8 |
| Word frequency | 1,099 | 1,998 | **1.8×** | 698 | 312 | 74.5 |
| Format 1,000,000 lines | 288 | 1,463 | **5.1×** | 961 | 366 | 85.9 |
| HTML template | 86.3 | 218 | **2.5×** | 344 | 281 | 15.5 |
| Sort integers | 376 | 525 | **1.4×** | 540 | 131 | 76.6 |
| Sort strings | 479 | 622 | **1.3×** | 528 | 288 | 309 |
| HTTP server, requests/s | 52,425 | 38,781 | **1.4×** | 12,975 | 36,239 | 64,710 |
| 20 TLS 1.3 connections | 59.2 | n/a | n/a | 68.4 | 37.6 | 53.3 |
| Hello world | 2.13 | 2.96 | **1.4×** | 11.9 | 1.91 | 1.28 |
| Micro: fib(30) | 88.9 | 566 | **6.4×** | 118 | 5.53 | 3.81 |
| Micro: n-body | 490 | 907 | **1.9×** | 318 | 5.93 | 2.95 |

n/a: the core of Tcl 8.6 has no JSON parser and no TLS. tclsh with tcllib and tcltls can do both, and the host had neither. The runner now takes the two packages with `--tcl-deps`.

![The speed of ztcl, Python, Go, and Zig against tclsh on each task, on a log scale](site/bench/summary-light.svg)

What the numbers show:

- **Against tclsh:** ztcl is faster on all 9 tasks, 1.8 times at the median. It is 10.5 times as fast on CSV with the same Tcl script, where most of the time is in `regexp`. The smallest ratio is 1.3 times, on the sort of strings. On base64, ztcl takes 136 ms and tclsh 186 ms. The fix of the slow `read` on a binary channel ([#696](https://github.com/beetlebugorg/ztcl/issues/696)) is in this build.
- **Against Python:** ztcl is faster on JSON (2.0 times), string formatting, templates, the two sorts, and the HTTP server (4.0 times). The sort of strings has a wide spread. Python is faster on base64 (1.7 times), CSV (1.3 times), the web log regex (4.3 times), and word frequency (1.6 times). On TLS, ztcl takes 59.2 ms and Python 68.4 ms at the median, but the two spreads overlap.
- **Against Go and Zig:** Go is faster on 7 of 11 real tasks, and Zig on all of them. ztcl is faster than Go on JSON, string formatting, templates, and the HTTP server (Go with `GOMAXPROCS=1`). The Zig programs for the web log, CSV, and templates use a hand-written scan, because the Zig standard library has no regular expressions, CSV parser, or template engine.
- **The JIT:** on the real tasks, the time is in built-in commands, and the JIT changes it by less than the spread. It cuts recursive fib from 160 to 88.9 ms. On the n-body float loop, ztcl is behind Python (490 against 318 ms) and far behind Go and Zig.

### The times of each task

![Charts of base64, JSON, and CSV in each language](site/bench/data-light.svg)

![Charts of the web log, word frequency, string formatting, and template tasks](site/bench/text-light.svg)

![Charts of the two sort tasks](site/bench/sort-light.svg)

![Charts of the HTTP server and TLS tasks](site/bench/net-light.svg)

![A chart of hello world](site/bench/start-light.svg)

![Charts of the micro benchmarks fib and n-body](site/bench/micro-light.svg)


## Micro benchmarks against tclsh

Each section names its source:

- "The interpreter", "A 10-million-pass integer loop", and "Threads" come from one run of the workflow `bench.yml` with `site` set on the tag `v1.0.0-beta.10`, on 2026-12-05, on a GitHub `ubuntu-latest` runner (4 vCPU, AMD EPYC 9V74). The build is `ReleaseFast` for the CPU of the runner. The workflow builds `tclsh` 8.6.16, 9.0.5, and 9.1.0 from their source releases, each with its Thread package.
- "JSON" and "Size" come from a GitHub `ubuntu-latest` runner (4 vCPU, AMD EPYC). They are the median of 3 runs of the workflow `bench.yml` with `site` set, on 2026-11-27. The three runs had three CPU models: AMD EPYC 9V45, 9V74, and 7763. Each build is `ReleaseFast` for the CPU of the runner, and `tclsh` 8.6.16 with Thread 2.8.11 is a build of the source release.
- "The JIT" comes from `tools/bench-site.py` on an Intel Core i7-6700K (4 cores, 8 hardware threads, 4.0 GHz, AVX2) with Linux 7.3, on 2026-11-29, with a `ReleaseFast` build of `v1.0.0-beta.4`. The runner has no hardware counter for `perf`.
- "Larger programs", "Text", and "Point procs" come from the same Intel machine, on the date of each section.
- "`ztcl::tensor`" comes from the same Intel machine, with a build of `main`.
- "Raspberry Pi 5 (arm64 Linux)" comes from `tools/bench.py` on a Raspberry Pi 5 (4 GB, 4 Cortex-A76 cores at 2.4 GHz) with Linux 6.18.65, on 2026-12-05, with a `ReleaseFast` build of `main` at b590cd79. `tclsh` 8.6.16, 9.0.5, and 9.1.0 are builds of the `core-` tags of the source, with the default `configure` and `--disable-shared`.

The scripts are in [`bench/`](../bench). Run them yourself:

```sh
zig build -Doptimize=ReleaseFast
python3 -I tools/bench-site.py --tclsh 8.6.16=PATH --tclsh 9.0.5=PATH --tclsh 9.1.0=PATH
gh workflow run bench.yml -f site=true
```

## The interpreter

CPU milliseconds of the whole process, best of 11 runs, one thread. `--no-jit` is the bytecode interpreter, and the default has the JIT. Lower is faster.

| Benchmark | ztcl `--no-jit` | ztcl | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---|---|---|---|---|
| `sum.tcl`: 1 million `expr` and `incr` | 14.9 | 1.5 | 43.2 | 48.7 | 48.3 |
| `fib.tcl`: fib 25, about 250,000 calls | 16.2 | 9.0 | 38.8 | 41.8 | 42.0 |
| `nested.tcl`: 1000 x 1000, `lappend`, `llength` | 33.2 | 19.0 | 56.8 | 70.3 | 72.1 |
| `strbuild.tcl`: 500,000 `append` | 21.5 | 18.1 | 52.6 | 87.8 | 85.8 |
| `foreach.tcl`: 10 passes over 100,000 items | 15.8 | 5.7 | 25.6 | 33.8 | 32.6 |
| `dict.tcl`: 200,000 `dict incr`, 200,000 `dict get` | 21.5 | 15.6 | 37.5 | 46.0 | 49.1 |
| `dictgrow.tcl`: 200,000 new keys, 200,000 `dict get` | 75.5 | 71.4 | 91.0 | 136.7 | 140.5 |
| `readloop.tcl`: 200,000 `llength` and `lindex` on a string | 18.7 | 13.9 | 19.9 | 29.0 | 28.6 |
| `dsum.tcl`: 1 million `expr` on doubles | 52.0 | 1.9 | 70.0 | 80.2 | 81.5 |


### A 10-million-pass integer loop

`sum` of `bench/sum.tcl` with 10,000,000 passes. Wall milliseconds of the call from `clock microseconds`, best of 5 runs.

| Runner | ms |
|---|---|
| ztcl `--no-jit` | 141.1 |
| ztcl `--no-jit-tier2` | 67.2 |
| ztcl (the default, JIT tier 2) | 8.3 |
| tclsh 8.6.16 | 413.4 |
| tclsh 9.0.5 | 423.9 |
| tclsh 9.1.0 | 424.6 |

## Raspberry Pi 5 (arm64 Linux)

CPU milliseconds of the whole process, best of 5 runs, one thread. ztcl runs in its default mode, with the JIT. Lower is faster.

| Benchmark | ztcl | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---|---|---|---|
| `sum.tcl`: 1 million `expr` and `incr` | 3.2 | 95.2 | 93.5 | 97.0 |
| `fib.tcl`: fib 25, about 250,000 calls | 16.2 | 84.9 | 86.7 | 86.5 |
| `nested.tcl`: 1000 x 1000, `lappend`, `llength` | 25.0 | 126.2 | 142.6 | 150.0 |
| `strbuild.tcl`: 500,000 `append` | 32.2 | 124.3 | 194.3 | 194.2 |
| `foreach.tcl`: 10 passes over 100,000 items | 8.9 | 52.0 | 61.2 | 61.6 |
| `dict.tcl`: 200,000 `dict incr`, 200,000 `dict get` | 29.3 | 90.5 | 106.9 | 114.8 |
| `dictgrow.tcl`: 200,000 new keys, 200,000 `dict get` | 126.0 | 170.5 | 244.2 | 247.6 |
| `readloop.tcl`: 200,000 `llength` and `lindex` on a string | 20.0 | 52.1 | 63.8 | 61.6 |
| `dsum.tcl`: 1 million `expr` on doubles | 3.3 | 152.6 | 154.5 | 157.0 |
| `lsort_int.tcl`: 300,000 integers, random, in order, and in reverse | 261.4 | 830.5 | 824.5 | 825.8 |
| `lsort_real.tcl`: 300,000 reals, increasing and decreasing | 205.6 | 696.2 | 696.8 | 704.7 |
| `lsort_str.tcl`: 200,000 short words, as strings, with no case, and as a dictionary | 470.0 | 1134.9 | 1166.8 | 1219.9 |

The command:

```sh
zig build -Doptimize=ReleaseFast
python3 -I tools/bench.py --ztcl zig-out/bin/ztcl --tclsh 8.6.16=PATH --tclsh 9.0.5=PATH --tclsh 9.1.0=PATH
```

## The JIT

User CPU instructions of the whole process, in millions, from `perf stat -e instructions:u`, 2026-11-29. Instruction counts do not change with the load of the machine.

| Script | `--no-jit` | `--no-jit-tier2` | default | tclsh 8.6.16 |
|---|---|---|---|---|
| `sum.tcl` | 254.5 | 90.6 | 19.7 | 684.2 |
| `dsum.tcl` | 658.5 | 541.6 | 24.2 | 1212.5 |
| `nested.tcl` | 307.8 | 125.3 | 67.0 | 933.7 |
| `foreach.tcl` | 195.2 | 80.1 | 46.3 | 387.1 |
| `dict.tcl` | 246.6 | 173.8 | 166.0 | 555.3 |
| `dictgrow.tcl` | 639.9 | 563.6 | 576.6 | 825.6 |
| `readloop.tcl` | 159.6 | 109.6 | 105.6 | 303.1 |
| `strbuild.tcl` | 265.6 | 201.8 | 197.3 | 812.4 |
| `fib.tcl` | 150.4 | 91.6 | 91.6 | 600.9 |

### Larger programs

Three programs of [kostya/benchmarks](https://github.com/kostya/benchmarks): the brainfuck interpreter `bf.tcl`, its TclOO form `bf_oo.tcl`, and `base64`. Each output of ztcl equals the output of `tclsh`. Wall time in seconds, best of 5 runs, each run pinned to one core with `taskset`. `bf` uses `small.b`, a shorter form of `bench.b`. Other jobs shared the machine, so these times are rough.

| Program | `--no-jit` | `--no-jit-tier2` | default | tclsh 8.6.16 |
|---|---|---|---|---|
| `bf.tcl small.b` | 0.84 | 0.65 | 0.65 | 2.73 |
| `bf_oo.tcl small.b` | 4.22 | 3.40 | 3.70 | 8.17 |
| `base64/test.tcl` | 4.88 | 5.78 | 5.81 | 5.84 |

## Threads

Wall milliseconds that each script prints, best of 5 runs, against `tclsh` 8.6.16 with Thread 2.8.11, and `tclsh` 9.0.5 and 9.1.0 with Thread 3.0.7. The runner has 4 vCPU, and the scripts use 4 to 8 threads.

```sh
ztcl --allow thread,event,package,clock bench/thread_pipe.tcl
tclsh bench/thread_pipe.tcl
```

| Benchmark | ztcl | tclsh 8.6.16 | tclsh 9.0.5 | tclsh 9.1.0 |
|---|---|---|---|---|
| `thread_map.tcl`: 1,000,000 integers in 8 parts, a proc on each | 121 | 266 | 282 | 281 |
| `thread_pipe.tcl`: 4 stages, 100,000 messages | 537 | 465 | 1,604 | 1,609 |
| `thread_tsv.tcl`: 8 threads, 100,000 `tsv::incr` each, one element | 249 | 1,352 | 1,609 | 1,795 |
| `thread_tsv.tcl`: the same, 8 elements | 437 | 1,756 | 2,237 | 2,266 |
| `thread_tpool.tcl`: 8 workers, 100,000 jobs | 508 | 545 | 558 | 603 |

## JSON

MB/s of the input text, best of 5 runs, from `tools/bench-stdlib.py` on the three standard files of the simdjson benchmarks. Each program times its own work, so the process start and the file read are not in the number. Higher is faster. The C libraries simdjson and yyjson are in the TSV file of the workflow.

`parse` makes the native value of each runtime: a Tcl dict, a JS object, a Python dict, or a Go `interface{}`.

| Runtime | twitter | canada | citm_catalog |
|---|---:|---:|---:|
| **ztcl `ztcl::json parse`** | **1,180** | 379 | **1,348** |
| Python `orjson` | 820 | **523** | 751 |
| Node.js `JSON.parse` | 595 | 201 | 629 |
| Python `pysimdjson` | 493 | 442 | 587 |
| Python `json` | 319 | 67 | 293 |
| Go `encoding/json` | 125 | 87 | 132 |
| tclsh with tcllib `json` | 3.8 | 2.2 | 4.8 |

`query` reads one value at a path. `ztcl::json get` walks the structural index and makes only the value at the end.

| Runtime | twitter | canada | citm_catalog |
|---|---:|---:|---:|
| **ztcl `ztcl::json get`** | **2,200** | **798** | **2,489** |
| Python `orjson` | 821 | 521 | 626 |
| Node.js | 601 | 200 | 628 |
| Python `pysimdjson` | 484 | 439 | 506 |
| Python `json` | 317 | 67 | 313 |
| Go `encoding/json` | 127 | 86 | 129 |

## Text

MB/s of UTF-8 input, best of 5 runs, from `bench/text/run.sh` on five generated texts of 1,000,000 bytes or more (English, French with accents, Chinese, Hindi, and emoji sequences). The clock is the CPU time of the thread. ztcl reads UTF-8 in place. ICU 78.3 runs on UTF-16 that it gets before its clock starts. The two give the same counts of clusters, words, and sentences on each text, except Chinese words, where ICU uses a dictionary. Higher is faster. The numbers are from one x86-64 Linux machine on 2026-11-27.

| Text | ztcl graphemes | ICU graphemes | ztcl words | ICU words | ztcl sentences | ICU sentences |
|---|---:|---:|---:|---:|---:|---:|
| English | **4,363** | 30 | **74** | 48 | **398** | 117 |
| French | **159** | 39 | **86** | 60 | **181** | 155 |
| Chinese | **114** | 65 | 87 | 12 (dictionary) | 154 | **210** |
| Hindi | **156** | 88 | **143** | 140 | 150 | **298** |
| Emoji | **146** | 71 | **115** | 78 | 111 | **160** |

A count of grapheme clusters in ASCII and Latin text goes 16 or 32 bytes at a time with vector instructions, so English is fast. A sentence walk skips runs of ASCII bytes with no terminator the same way. `ztcl::text width` is 11,952 MB/s on the English text and 69 to 96 MB/s on the others.

## Point procs

A `point proc` compiles one body to a vector program over blocks of 1024 points. The fuzzy skin proc of `zig build bench`, over 10 million points, 2026-11-23:

| Path | Time for each point |
|---|---|
| Vector path | 15.1 ns |
| Bytecode | about 231 ns |

The two paths give the same results, bit for bit.

## `ztcl::tensor`

The example `llm` of [AI and numeric work](usecases/ai.md) runs the 15M model of llama2.c (stories15M) on `ztcl::tensor`. The numbers are tokens per second, best of 3 runs, in one window with a load average of 2 to 3. Greedy takes the most likely token, and sampled uses the temperature and the seed. In each row, the text is the same as the text of `run.c` of llama2.c, byte for byte. These numbers come from `main` (PRs [#973](https://github.com/beetlebugorg/ztcl/pull/973) and [#974](https://github.com/beetlebugorg/ztcl/pull/974)), not from `v1.0.0-beta.4`.

| Runner | Greedy, tokens/s | Sampled, tokens/s |
|---|---:|---:|
| ztcl, 1 thread | 290 | 273 |
| ztcl `--tensor-threads 2` | 344 | 318 |
| `run.c`, `-O3` | 73 | 71 |
| `run.c`, `-Ofast -march=native` | 247 | 250 |

With 1 thread, ztcl loads the model in 38 ms and has a peak RSS of 113 MB. `run.c` with `-Ofast -march=native` has a peak RSS of 65 MB. `v1.0.0-beta.4` gives 205 greedy and 164 sampled tokens per second, loads the model in 512 ms, and has a peak RSS of 960 MB.

## Size

ztcl is one static binary and links no library. A CI gate (`tools/size-report.sh --check`) keeps the stripped x86-64 Linux runner with all modules under 6 MB, and `ztcl.wasm` with its modules under 1.5 MB. On the runner, the stripped `ReleaseFast` runner is 5,180,328 bytes (2,143,942 with gzip -9), and `ztcl hi.tcl` with one `puts` starts in 0.63 ms, the median of 50 runs (`tclsh` 8.6.16: 2.17 ms). `ztcl.wasm` is 1,488,640 bytes, and 507,742 with gzip -9.
