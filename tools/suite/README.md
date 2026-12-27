# Suite tools

The Tcl test suites, the tcllib tests, the thread tests, and the comparisons with tclsh. `./dev suite` runs the Tcl suite with these files ([docs/dev/dev-tool.md](../../docs/dev/dev-tool.md)). Use the suite runner for the counts of AGENTS.md: with the default runner, about 1,100 tests skip.

```sh
zig build -Doptimize=ReleaseSafe -Dtcl-api=8.6 suite-runner
./dev suite run                    # the 37 core files of core-8-6-16
./dev suite run -all -j 0          # all 152 files
```

## httpserver.tcl

The HTTP server for `httpPipeline.test`, on 127.0.0.1 and a free port. `./dev suite run` starts it and changes the address of the pages in its copy of the test file. The file has 5,988 tests, and most of their time is waiting, so they run in parts at one time: 64 for all tests, 16 for a sample.

```sh
./dev suite run httpPipeline.test              # each 60th test: 30 seconds
./dev suite run -pipeline 1 httpPipeline.test  # all tests: 8 minutes
```

The check `suite-9.1-pipeline` of the nightly run takes all of them. The real tclsh 9.1.0 passes 1,963 of the 1,996 tests of one thread level with this server. The 33 others have at most 3 ms between two requests, and which ones they are changes with the machine.

## tcltest.tcl and tcltest-end.tcl

A small stand-in for the tcltest package, for the test files of Tcl. `tcltest.tcl` runs before a test file, and `tcltest-end.tcl` runs after it and prints the counts and the reason of each skip.

```sh
ztcl --keep-going --scripts tools/suite/tcltest.tcl path/to/tcl/tests/set.test tools/suite/tcltest-end.tcl
```

The end of a run of `set.test` of core-8-6-16 with the default `ztcl` program:

```text
skipped	testset2	1
pass 61 fail 2 skip 1
```

## new-fails.tcl

Compares two records of the suite (`./dev suite run -records`): each test that passes in the old one and fails in the new one, and each test of the old one that the new one does not run. The workflow Windows nightly runs the Tcl 9.1 suite on Windows each night and compares its records with the night before, so it reports each change once.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/suite/new-fails.tcl OLD NEW
```

## suite-check.tcl

Compares the pass counts of a full suite run with `docs/dev/suite-counts.tsv`. The pass count of each file must not drop.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/suite/suite-check.tcl files.tsv files-jit.tsv ?counts.tsv?
```

The two files are logs of `./dev suite run -all -out`, without and with `-j`. Not run here: it needs the logs of a full run. With no arguments it prints the usage line.

## suite-count.tcl

Counts the tests that a Tcl test file defines, with a real tclsh. The file runs in a safe interpreter, and no test body runs.

```sh
tclsh tools/suite/suite-count.tcl path/to/file.test
```

```text
binary.tcl 104
```

## The data files of `./dev suite pages`

| File | What it has |
|---|---|
| `suite-areas.tsv` | The area of each test file of the Tcl 8.6.16 suite. |
| `suite-buckets.tsv` | The rules that put each test that does not pass in a bucket. |
| `suite-internals.tsv` | The test commands of the Tcl test binary that block the bucket `internals`. |
| `suite-scope.tsv` | The scope of each test file (in, decide, na), its test count, and the reason. |
| `suite9-buckets.tsv` | The rules of the Tcl 9.1.0 suite. They come before the rules of `suite-buckets.tsv`. |
| `suite9-scope.tsv` | The scope of each test file of Tcl 9.1.0, its test count, and the reason. |

## compat-nightly.tcl

The nightly counts of the Tcl suites, for the job `compat-nightly` of `.github/workflows/bench-nightly.yml`.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/suite/compat-nightly.tcl collect --out FILE TAG:MODE:FILES.tsv ...
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/suite/compat-nightly.tcl compare --dir DIR --out FILE
zig-out/bin/ztcl --allow file,channels --tclsh tools/suite/compat-nightly.tcl selftest
```

`selftest` prints:

```text
ok: the rule of compare
```

## diff-tclsh.tcl

Compares the core commands of ztcl with tclsh on generated scripts, for wrong results with no error (#1232). Each script runs in each mode of ztcl: no JIT, the JIT at threshold 0, the JIT, and no inline.

```sh
ztcl --allow file,channels,exec --tclsh tools/suite/diff-tclsh.tcl -r RUNNER ?-t TCLSH? ?-n COUNT? ?-s SEED? ?-c CASES? ?-k DIR? ?--tcl 8.6|9.1? ?--aot? ?--only SEED? ?--print?
```

A run of 20 scripts (`-r zig-out/bin/ztcl -t tclsh8.6 -n 20`):

```text
20 scripts, 600 cases, with thread::send, modes no-jit jit0 jit no-inline, 0 differences
```

## unit-tclsh.tcl

Runs the Tcl unit tests of `tests/unit/` in a real tclsh, and lists each case where tclsh gives another result than the test expects. A case with `-ztcl` shows a behavior of ztcl only.

```sh
tclsh8.6 tools/suite/unit-tclsh.tcl ?-v? FILE|DIR ...
```

A run on one file:

```text
tclsh 8.6.16: 103 same, 0 differ, 1 ztcl only, 0 ztcl only but same, 0 skipped
```

## case-check.tcl

Prints the case maps and the case classes of each code point from 0 to 0x1FFFF, one line each. Run it in tclsh and in ztcl, and compare the outputs or their SHA-256.

```sh
tclsh8.6 tools/suite/case-check.tcl > tclsh.txt
zig-out/bin/tclsh tools/suite/case-check.tcl > ztcl.txt
```

The first lines (the code point, the lowercase, the uppercase, the titlecase, `string is upper`, and `string is lower`):

```text
0 0 0 0 0 0
1 1 1 1 0 0
2 2 2 2 0 0
```

## tcllib-tests.tcl and tcllib-shim.tcl

Runs test files of tcllib 2.0 on ztcl, over the built-in modules. The tool fetches tcllib 2.0 to `zig-out/tcllib` with a SHA-256 check. `tcllib-shim.tcl` has the commands of the test harness of tcllib.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/suite/tcllib-tests.tcl [-r runner] NAME ...
```

A run of `json` prints each failed test and the counts:

```text
    FAIL json-tcl-8.6: code 1
json.test        pass 506 fail 6 skip 0
```

## thread-tests.tcl

Runs the thread tests of `tests/thread/` and prints the counts of each file.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/suite/thread-tests.tcl [-r runner] [-x flags] [-n runs] [-p prelude] [file.tcl ...]
```

```text
agent.tcl            pass 48 fail 0, 1 of 1 runs
```

## unikernel-test.tcl

Runs the thread tests with each thread in the ztcl unikernel (`thread::create -isolation vm`). Build first with `zig build` and `zig build unikernel`.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/suite/unikernel-test.tcl
```

Not run here: it needs `/dev/kvm` and `/dev/vhost-vsock`. With no access, it prints the reason and skips.
