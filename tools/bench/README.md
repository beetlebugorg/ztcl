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

### Measuring a change of speed

Measure a change on a loaded host with instruction counts first, and with wall times second ([docs/dev/speed-pgw.md](../../docs/dev/speed-pgw.md) has an example):

1. Build the base and the change with `zig build -Doptimize=ReleaseFast --prefix DIR`, each into its own folder.
2. Run `jit-perf.tcl -r DIR/bin/ztcl --show FLAGS` for each build in the three modes: `--no-jit`, `--no-jit-tier2`, and no flag. Compare the counts of each script.
3. For a script outside `bench/`, run `perf stat -x, -e instructions:u -- DIR/bin/ztcl SCRIPT` on each build.
4. For the WebAssembly build, build `zig build wasm` for each side, and count the instructions of a `node` process that makes an `Interp` of `web/ztcl.mjs` with the module and runs `eval` of the script. The JIT of node adds noise of about 1% to such a count.
5. For wall times, run the two builds in turn on one core (`taskset -c N`), 11 runs each, and take the median of each. Give the load of the host with the numbers.
6. For the compile time of tier 1, give the code bytes of `--jit-stats` and the user instructions of the compile of a large app (`compile-bench.zig`).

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

## html-search.tcl

Compares two ways to get the text of the pages of a site for a search index: the regexp passes of `fm::search` in Flight Manual (`lib/search.tcl`, the procs `plain` and `text`), and `ztcl::html text` (ztcl#2112). It reads the part from `<main>` to `</main>` of each `.html` file under a folder, and prints the best time of each way and the words that each one finds.

```sh
zig-out/bin/ztcl --allow file,channels,clock,package --tclsh tools/bench/html-search.tcl ?--runs N? DIR
```

On the 1,215 pages of the site (`tools/docs/site.tcl`, 15.4 MiB of main parts), a ReleaseFast `ztcl` program, Windows 11, Intel Core i7-1165G7, 2026-12-10, best of 3 runs:

```text
| Way | ms | MB/s |
|---|--:|--:|
| fm::search regexp passes | 2215.1 | 7.3 |
| ztcl::html text | 166.8 | 96.5 |

| Words | Count | Examples |
|---|--:|---|
| In both | 8973 | |
| Only from the regexp passes | 40 | 250000, 57600, arse, ath, ccess, efore, egister, elete, etup, ey |
| Only from ztcl::html | 1884 | 10all, 115200250000576009600, 11all, 12all, 12beta, 13beta, 14beta, 14json, 15beta, 16beta |
```

The words differ where a tag sits inside a word or between two words with no space. The regexp passes make each tag a space, so `<var>R</var>egister` gives the word `egister`, and an entity other than the five of `fm::search::text` gives words such as `nbsp`. `ztcl::html text` gives the text as `textContent` does, so `<var>R</var>egister` gives `register`, and two links with no space between them, such as `beta.12</a><a>All releases`, give one word `12all`. A browser shows such links apart because of their CSS.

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

## why-numbers.tcl

Makes the tables of the sizes, the start times, and the memory of the pages of `docs/why/`: `onefile-size`, `edge-start`, `browser-size`, and `embed-interp`. `--write` puts them in the pages, and `--check` compares the sizes of the pages with new builds. `why-launch.zig` starts each measured run. [docs/why/numbers.md](../../docs/why/numbers.md) tells how to run it.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock,env --tclsh tools/bench/why-numbers.tcl [--ztcl PATH] [--wasm FILE] [--runs N] [--write] [--check] TABLE ...
```

The output of `--wasm FILE browser-size` with the file of the npm package:

```text
## browser-size

| File | Version | Bytes |
|---|---|---:|
| `ztcl.wasm` | ztcl 1.0.0-beta.26 | 4,311,374 |
| `ztcl.wasm` with `gzip -9` | ztcl 1.0.0-beta.26 | 1,494,559 |

Measured on 2026-12-21.
```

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

## gpu-prof.tcl

The speed of `ztcl::tensor` on the GPU: the ops of a small transformer one by one, then one training sample in sections. Build with `-Dgpu=true` first.

```sh
zig-out/bin/ztcl --allow gpu,clock,package --gpu-memory 8000000000 --tclsh tools/bench/gpu-prof.tcl bf16
```
