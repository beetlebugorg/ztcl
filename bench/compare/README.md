# Comparison benchmarks

The same tasks in ztcl, one or more releases of Tcl (`tclsh`), Python 3, Go, and Zig. Each program is the code that a fluent user of the language writes with its standard library. The real-world tasks come first. `fib` and `nbody` are micro benchmarks, and the charts label them so. The tasks `awfy_*` are Tcl ports of the programs of the Are We Fast Yet suite (#2469), with the check of the result of each program. They have no Python, Go, or Zig program yet. The summary and `results.tsv` give two geometric means of the time of each language against the baseline tclsh: `geomean_awfy` over the `awfy_*` tasks, the headline number, and `geomean_other` over the other tasks with a time, so that the micro tasks do not weigh in the first.

## Run

Build ztcl first, then run the suite from the root of the repository:

```sh
zig build -Doptimize=ReleaseFast
RUN="zig-out/bin/ztcl --allow file,channels,exec,socket,clock,env --tclsh bench/compare/run.tcl"
CHART="zig-out/bin/ztcl --allow file,channels --tclsh bench/compare/chart.tcl"
$RUN --check --tcl-deps DIR    # small inputs: the outputs must agree
$RUN --tcl-deps DIR            # the full run, 30 minutes or more
$CHART                         # docs/site/bench/*.svg from results.tsv
$CHART --markdown              # the table of docs/performance.md
```

For the published numbers, run `quiet-run.tcl` on a quiet machine. It builds no ztcl. It runs the output check, the rounds, the charts, and `tools/bench/bench-site.tcl` in one window, and prints the summary:

```sh
zig-out/bin/ztcl --allow file,channels,exec,socket,clock,env --tclsh bench/compare/quiet-run.tcl --ztcl zig-out/bin/ztcl \
    --tclsh 8.6=/opt/tcl8.6/bin/tclsh8.6 --tclsh 9.0=/opt/tcl9.0/bin/tclsh9.0 --tclsh 9.1=/opt/tcl9.1/bin/tclsh9.1 \
    --tcl-deps 8.6=DIR86 --tcl-deps 9.0=DIR90 --tcl-deps 9.1=DIR91
```

The runner needs a `tclsh`, Python 3 (the programs of `py/` are measured), Go, and Zig 0.17.0 (`--zig PATH`). `--only json,csv` runs some tasks, and `--langs ztcl,go` runs some languages.

## More than one tclsh

`--tclsh [NAME=]PATH` names a tclsh, and each one more adds a release. Each release is a language of its own, `tclshNAME`, such as `tclsh9.1`, with its row in `results.tsv` and its bar in the charts. With no NAME, the name is the version that the tclsh gives, such as `9.1`. With no `--tclsh`, the runner uses `tclsh` on the PATH. The newest release is the baseline: the summary chart and the column "ztcl vs tclsh" compare with it, and the `baseline` line of `results.tsv` names it. The outputs of each release must equal the outputs of the other languages.

## The Tcl packages for tclsh

The core of Tcl has no JSON parser and no TLS. The `json` and `tls` tasks of `tclsh` use two packages: `json` and `json::write` of tcllib, and `tls` of tcltls. `--tcl-deps DIR` gives a folder with the two packages. The runner puts the folder and each folder in it in `TCLLIBPATH`. With no `--tcl-deps`, the two tasks of `tclsh` are n/a.

A tcltls binary loads only in the release of Tcl that it was built against. With more than one tclsh, give each release its folder: `--tcl-deps 9.1=DIR` gives DIR to the tclsh with the name 9.1 only, and a DIR with no name goes to each other tclsh.

1. Download tcllib 2.0 and tcltls 2.0.1 from the unversioned files of their projects on core.tcl-lang.org (`/tcllib/uvlist` and `/tcltls/uvlist`). Compare each hash with the hash on that page. tcllib also publishes `tcllib-2.0.SHA256`.
2. Copy the folder `modules` of tcllib to `DIR/tcllib2.0`. The `json` package then uses its pure Tcl parser, because the C form `tcllibc` needs critcl.
3. Build tcltls against the Tcl of each `tclsh` and the OpenSSL of the system: `configure --with-tcl=FOLDER_OF_tclConfig.sh --prefix=P --exec-prefix=P`, `make binaries`, and `make install-lib-binaries`. Then move `P/lib/tcltls2.0.1` to `DIR`.

The runner stops when a tclsh has a folder of packages and cannot load a package. `results.tsv` has the version of each package on the line of each tclsh.

## How it measures

- Each time is the wall clock of the whole process in milliseconds, from the start of the process to its exit. It includes the start of the runtime and the read of the input file. The `hello` task shows the start alone.
- The `http` task gives requests for each second: `load/load.zig` sends GET requests one after the other on one keep-alive connection for 3 seconds. Each server uses one thread (`GOMAXPROCS=1` for Go).
- The `tls` task opens 20 connections to a Go TLS 1.3 server (`go/tlsserver.go`, X25519, ECDSA P-256). Each client checks the certificate, reads 1 MiB, and closes.
- Before the rounds, a pre-flight check stops the run when the 1-minute load average is over 1.0, or when another process uses more than 10 % of a CPU over 2 seconds. The check waits up to `--wait-quiet` seconds (300) for the load to fall. `--force` runs on a busy machine and writes the problems to `results.tsv`. The check also prints a note when the CPU governor is not `performance`.
- A warm-up round (`--warmup`, 1 by default) runs each program once and fills the page cache. The runner compares the output of each language for each task, byte for byte, in that round, and stops on a difference. The times of the warm-up round are not kept.
- A round runs each task once in each language, in a new random order. After 5 rounds, the runner goes on until the interquartile range of each value is at most 5 % of its median, or to 15 rounds. `--rounds N` runs exactly N rounds. Each run has `nice -n 10`.
- `--taskset CPUS` pins each measured program to those CPUs with `taskset -c`. `--taskset-aux CPUS` pins the load client of `http` and the TLS server of `tls`. Give the two different CPUs, so that the client and the server do not share one.
- At the end, the runner prints the median, the interquartile range as a share of the median, the extremes, and the count of runs of each value.
- `results.tsv` has the median, the quartiles, the extremes, and the count of runs of each value. Its comment lines have the CPU, `nproc`, the kernel, the CPU governor, the OS, the version of each tool and Tcl package, the result of the pre-flight check, and the load average at the start, after each round, and at the end.

## The charts

- `summary-light.svg` and `summary-dark.svg` have one row for each task. The axis is the speed against `tclsh` on a log scale. The bar is ztcl, and the gray marks are Python, Go, and Zig. The number at the right is ztcl against `tclsh`.
- `FAMILY-light.svg` and `FAMILY-dark.svg` have the times of each task of a family, with one bar for each language.
- `THEMES` in `chart.tcl` has the colors of the two themes.

## The tasks

| Task | Input | Work |
|---|---|---|
| `base64` | 16 MiB of random bytes | encode to base64, decode, compare |
| `json` | 25 MB of records | parse to native values, write again with no spaces |
| `csv` | 1,000,000 rows of sales, some fields in quotes | sum the quantity and the revenue for each region and product |
| `weblog` | 200,000 lines of a web server log (22 MB) | match each line with a regular expression, count by status and path |
| `wordfreq` | 20 MB of text | lower case, split into words, the 20 most frequent words |
| `strfmt` | none | build one string of 1,000,000 lines from a format |
| `template` | none | render an HTML table of 100,000 rows, with HTML escapes |
| `sort_int`, `sort_str` | 1,000,000 integers or strings | read, parse, and sort |
| `http` | none | an HTTP/1.1 server with a small JSON body |
| `tls` | none | 20 TLS 1.3 handshakes and 1 MiB on each |
| `hello` | none | print one line and exit |
| `fib` (micro) | none | recursive `fib 30` |
| `nbody` (micro) | none | the n-body simulation of the Benchmarks Game, 50,000 steps |

## The programs

- `tcl/`: one script for `tclsh` and ztcl. `ztcl/` has the scripts that use a command of ztcl: `ztcl::json` and `ztcl::tls`. `csv.tcl` splits each line with a regular expression, because the core of Tcl has no CSV parser. The `json` task of `tclsh` uses tcllib `json` and `json::write`, and the `tls` task uses tcltls `tls::socket`.
- `py/`: Python with its standard library.
- `go/`: Go with its standard library, built with `go build`.
- `zig/`: Zig with its standard library, built with `-OReleaseFast`. The Zig standard library has no regular expressions, CSV parser, or template engine, so `weblog`, `csv`, and `template` use a small hand-written scan.
- `gen.tcl` makes the inputs from fixed seeds (`tools/lib/rng.tcl`).
