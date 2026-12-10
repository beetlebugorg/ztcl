# Benchmarks

The benchmarks of ztcl, the size reports, and the nightly records. Run a benchmark on a quiet machine with a ReleaseFast `ztcl` program (`zig build -Doptimize=ReleaseFast`). A Debug `ztcl` program gives slow times. A time counts only when ztcl gives the same result as tclsh.

## bench.tcl

Runs the scripts of `bench/` on ztcl and on one or more tclsh, and prints a Markdown table of the best wall times.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl ?--ztcl PATH? ?--ztcl-arg ARG ...? ?--tclsh ?NAME=?PATH ...? ?--runs N? ?SCRIPT ...?
```

A run of two scripts with a Debug `ztcl` program (`--tclsh tclsh8.6 --runs 1 bench/dictgrow.tcl bench/dict.tcl`):

```text
| Benchmark | ztcl (ms) | tclsh 8.6.16 (ms) |
|---|---|---|
| `dictgrow.tcl` | 488.1 | 117.1 |
| `dict.tcl` | 151.8 | 62.7 |
```

## bench-site.tcl

Measures the numbers that the site, the README, and `docs/performance.md` quote, and prints them as Markdown tables.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-site.tcl --ztcl PATH --tclsh [NAME=]PATH ... [--out FILE]
```

Not run here: a full run lasts several minutes and needs a ReleaseFast `ztcl` program.

## bench-stdlib.tcl

Runs the outside benchmarks of the standard library modules (json, http, tls, sqlite) and writes `bench.md` and `bench.tsv` to `zig-out/bench`.

```sh
ztcl --allow file,channels,exec,socket,env,clock --tclsh tools/bench/bench-stdlib.tcl ?--only json,http,tls,sqlite? ?--quick? ?--check GATES? ?--out DIR?
```

Not run here: it needs the outside data sets and several minutes.

## bench-nightly.tcl

The nightly benchmarks of `.github/workflows/bench-nightly.yml`. `run` writes one TSV file for a night, and `compare` compares the nights.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-nightly.tcl run --ztcl PATH [--tclsh PATH] --out FILE
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-nightly.tcl compare --dir DIR [--repo OWNER/NAME] --out FILE
zig-out/bin/ztcl --allow file,channels --tclsh tools/bench/bench-nightly.tcl selftest
```

`selftest` prints:

```text
ok: the rule of compare
```

## data-branch.tcl

Adds the file of one night to the branch `bench-data` of origin, as `DIR/YYYY-MM-DD.tsv`. The nightly workflows run it.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock,env --tclsh tools/bench/data-branch.tcl DIR FILE "SUBJECT"
```

Not run here: it pushes to origin.

## jit-perf.tcl

Counts the user instructions of the `ztcl` program on `puts hi` and on each script of `bench/`, and compares the counts with `bench/jit-baseline.tsv` or with the gates of `bench/jit-gates.tsv`.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/jit-perf.tcl --record
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/jit-perf.tcl --check off
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/jit-perf.tcl --check jit
```

Not run here: it needs a ReleaseFast `ztcl` program and `perf`. It prints one line for each script with the count and the baseline.

## kostya.tcl

Runs programs of kostya/benchmarks (`bf`, `bf_oo`, `base64`) on ztcl and on a tclsh. It prints the output, the user instruction count, the peak memory, and the ratio of the counts.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/kostya.tcl [--only bf|bf_oo|base64] [--no-jit] [-r ztcl] [-t [NAME=]tclsh ...]
```

Not run here: it downloads the programs (`tools/fetch/fetch-kostya.tcl`) and needs `perf`.

## html-bench.zig

Prints the speed of the HTML tokenizer (`src/html/`) in MB/s of input, the best of 5 runs: with the vector scans of runs (`src/bytescan.zig`), and with each character through `consume`. It also prints the peak of the memory that the tokenizer holds beside the input. A folder gives each `.html` file under it.

```sh
zig build html-bench -- FILE|DIR ...
zig build html-bench -- --stress
```

For files, it prints three lines: the tokenizer with its vector scans, the tokenizer one character at a time, and the parse into a tree, each with its MB/s and the peak of the memory that it holds. On the 1,204 pages of the site (54.6 MB) the tree parse reads about 70 MB/s with a peak of 2.7 MB.

`--stress` makes documents of 1,000 to 1,000,000 tags in nine shapes (flat paragraphs, nested and closing tags, tags with attributes, one tag with many attributes, comments, character references, script data, and broken tags) and prints the MB/s and the time of a tag. It fails when the time of a tag at 1,000,000 tags is more than 3 times that at 10,000.

On the 1,204 pages of the site (54.6 MB), x86-64 with AVX2:

```text
runs     3731162 tokens  296.0 MB/s  peak 212142 bytes
no runs  3731162 tokens  135.5 MB/s  peak 252707 bytes
```

The scalar runs of the first tokenizer gave 200 MB/s on the same pages. On 21.8 MB of Japanese, Russian, and Greek text with LF line ends, the runs give 360 MB/s and the first tokenizer 187 MB/s.

## tls-bench.tcl

Prints the speed of the TLS record layer of ztcl (`zig build tls-bench`) for the native CPU and the baseline CPU, next to `openssl speed -evp` for the same AEADs.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/bench/tls-bench.tcl
```

Not run here: it builds two optimized programs, which lasts more than a minute.

## size-report.tcl and size-budget.tsv

Builds the `ztcl` program with each built-in module off in turn, and reports the size of each module. `--check` compares each size with its row in `size-budget.tsv` and fails when a module is more than 10 % above its row.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/size-report.tcl [--check] [--quick] [--plant BYTES] [--out DIR] [--no-wasm]
```

Not run here: it makes one release build for each module.

## wasm-size.tcl

Reports where the bytes of a WebAssembly module are: the sections, the exports, the largest functions, the code bytes of each group of functions, and the data segments.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/bench/wasm-size.tcl FILE.wasm [--top N] [--match TEXT] [--tsv]
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/bench/wasm-size.tcl FILE.wasm --parts [--same STRIPPED.wasm]
```

The start of the report for a small test module (`zig-out/wasm-out/answer.wasm --top 3`):

```text
file: 34 bytes, gzip -9: 54 bytes

sections
         5  type
         2  function
         5  export
         6  code

exports: 1 functions, 0 others
```
