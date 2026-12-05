# Compatibility

ztcl runs the test suite of Tcl 8.6.16: 152 files with 47,133 tests. The run is from 2026-12-02, at commit `c88f29e7`. 6,675 of the tests do not apply to ztcl. Of the 40,458 tests that apply, 38,813 pass (95.9 %) and 1,645 are open.

A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.

## Totals

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 47,133 | 100 % |
| Tests that apply | 40,458 | 85.8 % |
| Pass | 38,813 | 82.3 % |
| Open | 1,645 | 3.5 % |
| Do not apply | 6,675 | 14.2 % |

## What each result means

| Result | Applies | Meaning | Tests |
|---|---|---|--:|
| Pass | Yes | The test passes. | 38,813 |
| Bug | Yes | A bug in ztcl. | 1,030 |
| Missing feature | Yes | ztcl does not have the command or the option yet. | 503 |
| Message differs | Yes | The error message or the `-errorcode` differs from Tcl. | 112 |
| Tcl internals | No | The test needs a C test command or the memory debugger of the Tcl test binary. | 3,170 |
| Skipped by tclsh too | No | tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`. | 2,251 |
| Other platform | No | The test is for Windows or macOS, or needs a property of the host. | 738 |
| Absent by design | No | The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler. | 516 |

## Open tests by area

Each test file has one area in `tools/suite-areas.tsv`. The table has the areas with the most open tests first.

| Area | Files | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| Channels | 6 | 1,186 | 966 | 209 | 4 | 7 | 81.5 % |
| Commands and variables | 22 | 1,648 | 1,432 | 200 | 12 | 4 | 86.9 % |
| Packages and loading | 12 | 813 | 614 | 20 | 165 | 14 | 75.5 % |
| Interpreters and safety | 4 | 438 | 255 | 82 | 95 | 6 | 58.2 % |
| Files and paths | 9 | 559 | 387 | 116 | 4 | 52 | 69.2 % |
| Namespaces and objects | 5 | 781 | 650 | 101 | 12 | 18 | 83.2 % |
| Time and clock | 1 | 8,518 | 8,411 | 58 | 47 | 2 | 98.7 % |
| Binary and compression | 2 | 710 | 618 | 20 | 71 | 1 | 87.0 % |
| Regular expressions | 3 | 1,435 | 1,347 | 38 | 50 | 0 | 93.9 % |
| Sockets and HTTP | 5 | 311 | 261 | 6 | 43 | 1 | 83.9 % |
| Expressions and math | 6 | 15,270 | 15,234 | 36 | 0 | 0 | 99.8 % |
| Parser and bytecode | 10 | 681 | 646 | 32 | 0 | 3 | 94.9 % |
| Processes and environment | 6 | 151 | 116 | 35 | 0 | 0 | 76.8 % |
| Control flow and procs | 16 | 705 | 681 | 20 | 0 | 4 | 96.6 % |
| C API of Tcl | 12 | 2,192 | 2,172 | 20 | 0 | 0 | 99.1 % |
| Lists and dicts | 12 | 2,731 | 2,713 | 18 | 0 | 0 | 99.3 % |
| Strings | 7 | 2,134 | 2,119 | 15 | 0 | 0 | 99.3 % |
| Events, timers, and threads | 4 | 111 | 108 | 3 | 0 | 0 | 97.3 % |
| Encodings | 2 | 84 | 83 | 1 | 0 | 0 | 98.8 % |
| Windows only | 8 | 0 | 0 | 0 | 0 | 0 | - |

## Open tests by file

The table has the files with the most open tests first. A file with no test that applies has a dash in the column Pass %.

| File | Area | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|---|--:|--:|--:|--:|--:|--:|
| `tcltest.test` | Packages and loading | 159 | 2 | 0 | 157 | 0 | 1.3 % |
| `interp.test` | Interpreters and safety | 339 | 198 | 82 | 53 | 6 | 58.4 % |
| `clock.test` | Time and clock | 8,518 | 8,411 | 58 | 47 | 2 | 98.7 % |
| `reg.test` | Regular expressions | 1,015 | 930 | 35 | 50 | 0 | 91.6 % |
| `zlib.test` | Binary and compression | 72 | 0 | 1 | 71 | 0 | 0.0 % |
| `ioCmd.test` | Channels | 246 | 178 | 66 | 0 | 2 | 72.4 % |
| `trace.test` | Commands and variables | 278 | 213 | 65 | 0 | 0 | 76.6 % |
| `oo.test` | Namespaces and objects | 289 | 225 | 41 | 12 | 11 | 77.9 % |
| `io.test` | Channels | 442 | 382 | 57 | 2 | 1 | 86.4 % |
| `fileName.test` | Files and paths | 117 | 58 | 38 | 3 | 18 | 49.6 % |
| `namespace.test` | Namespaces and objects | 309 | 254 | 53 | 0 | 2 | 82.2 % |
| `chanio.test` | Channels | 388 | 334 | 50 | 2 | 2 | 86.1 % |
| `history.test` | Commands and variables | 62 | 17 | 45 | 0 | 0 | 27.4 % |
| `http11.test` | Sockets and HTTP | 42 | 0 | 0 | 42 | 0 | 0.0 % |
| `safe.test` | Interpreters and safety | 94 | 55 | 0 | 39 | 0 | 58.5 % |
| `ioTrans.test` | Channels | 69 | 31 | 36 | 0 | 2 | 44.9 % |
| `fCmd.test` | Files and paths | 173 | 136 | 17 | 0 | 20 | 78.6 % |
| `fileSystem.test` | Files and paths | 77 | 41 | 31 | 0 | 5 | 53.2 % |
| `info.test` | Commands and variables | 263 | 234 | 26 | 3 | 0 | 89.0 % |
| `expr.test` | Expressions and math | 14,151 | 14,126 | 25 | 0 | 0 | 99.8 % |
| `cmdAH.test` | Files and paths | 137 | 115 | 19 | 1 | 2 | 83.9 % |
| `binary.test` | Binary and compression | 638 | 618 | 19 | 0 | 1 | 96.9 % |
| `util.test` | C API of Tcl | 2,147 | 2,127 | 20 | 0 | 0 | 99.1 % |
| `main.test` | Processes and environment | 31 | 13 | 18 | 0 | 0 | 41.9 % |
| `var.test` | Commands and variables | 90 | 74 | 16 | 0 | 0 | 82.2 % |
| `unixFCmd.test` | Files and paths | 29 | 15 | 7 | 0 | 7 | 51.7 % |
| `basic.test` | Parser and bytecode | 112 | 100 | 9 | 0 | 3 | 89.3 % |
| `utf.test` | Strings | 144 | 132 | 12 | 0 | 0 | 91.7 % |
| `package.test` | Packages and loading | 402 | 391 | 11 | 0 | 0 | 97.3 % |
| `set-old.test` | Commands and variables | 153 | 142 | 11 | 0 | 0 | 92.8 % |
| `env.test` | Processes and environment | 18 | 8 | 10 | 0 | 0 | 44.4 % |
| `upvar.test` | Commands and variables | 57 | 47 | 6 | 0 | 4 | 82.5 % |
| `cmdMZ.test` | Commands and variables | 91 | 82 | 9 | 0 | 0 | 90.1 % |
| `config.test` | Commands and variables | 9 | 0 | 0 | 9 | 0 | 0.0 % |
| `dict.test` | Lists and dicts | 340 | 331 | 9 | 0 | 0 | 97.4 % |
| `expr-old.test` | Expressions and math | 444 | 435 | 9 | 0 | 0 | 98.0 % |
| `tailcall.test` | Control flow and procs | 29 | 20 | 7 | 0 | 2 | 69.0 % |
| `load.test` | Packages and loading | 8 | 0 | 0 | 0 | 8 | 0.0 % |
| `msgcat.test` | Packages and loading | 109 | 101 | 0 | 8 | 0 | 92.7 % |
| `uplevel.test` | Commands and variables | 57 | 49 | 8 | 0 | 0 | 86.0 % |
| `ooNext2.test` | Namespaces and objects | 57 | 50 | 2 | 0 | 5 | 87.7 % |
| `proc-old.test` | Control flow and procs | 74 | 67 | 7 | 0 | 0 | 90.5 % |
| `socket.test` | Sockets and HTTP | 164 | 157 | 6 | 0 | 1 | 95.7 % |
| `unload.test` | Packages and loading | 7 | 0 | 1 | 0 | 6 | 0.0 % |
| `execute.test` | Parser and bytecode | 77 | 72 | 5 | 0 | 0 | 93.5 % |
| `init.test` | Packages and loading | 36 | 31 | 5 | 0 | 0 | 86.1 % |
| `namespace-old.test` | Namespaces and objects | 126 | 121 | 5 | 0 | 0 | 96.0 % |
| `parse.test` | Parser and bytecode | 119 | 114 | 5 | 0 | 0 | 95.8 % |
| `word.test` | Parser and bytecode | 50 | 45 | 5 | 0 | 0 | 90.0 % |
| `error.test` | Commands and variables | 309 | 305 | 4 | 0 | 0 | 98.7 % |
| `exec.test` | Processes and environment | 91 | 87 | 4 | 0 | 0 | 95.6 % |
| `source.test` | Files and paths | 23 | 19 | 4 | 0 | 0 | 82.6 % |
| `cmdIL.test` | Lists and dicts | 140 | 137 | 3 | 0 | 0 | 97.9 % |
| `proc.test` | Control flow and procs | 29 | 26 | 3 | 0 | 0 | 89.7 % |
| `safe-stock.test` | Interpreters and safety | 4 | 1 | 0 | 3 | 0 | 25.0 % |
| `unixInit.test` | Processes and environment | 6 | 3 | 3 | 0 | 0 | 50.0 % |
| `apply.test` | Control flow and procs | 38 | 36 | 0 | 0 | 2 | 94.7 % |
| `compile.test` | Parser and bytecode | 98 | 96 | 2 | 0 | 0 | 98.0 % |
| `event.test` | Events, timers, and threads | 37 | 35 | 2 | 0 | 0 | 94.6 % |
| `format.test` | Strings | 257 | 255 | 2 | 0 | 0 | 99.2 % |
| `incr.test` | Commands and variables | 66 | 64 | 2 | 0 | 0 | 97.0 % |
| `lindex.test` | Lists and dicts | 83 | 81 | 2 | 0 | 0 | 97.6 % |
| `lsearch.test` | Lists and dicts | 118 | 116 | 2 | 0 | 0 | 98.3 % |
| `mathop.test` | Expressions and math | 349 | 347 | 2 | 0 | 0 | 99.4 % |
| `platform.test` | Packages and loading | 5 | 3 | 2 | 0 | 0 | 60.0 % |
| `regexpComp.test` | Regular expressions | 179 | 177 | 2 | 0 | 0 | 98.9 % |
| `set.test` | Commands and variables | 63 | 61 | 2 | 0 | 0 | 96.8 % |
| `stack.test` | Parser and bytecode | 3 | 1 | 2 | 0 | 0 | 33.3 % |
| `subst.test` | Parser and bytecode | 62 | 60 | 2 | 0 | 0 | 96.8 % |
| `switch.test` | Control flow and procs | 113 | 111 | 2 | 0 | 0 | 98.2 % |
| `append.test` | Commands and variables | 45 | 44 | 1 | 0 | 0 | 97.8 % |
| `appendComp.test` | Commands and variables | 43 | 42 | 1 | 0 | 0 | 97.7 % |
| `autoMkindex.test` | Packages and loading | 10 | 9 | 1 | 0 | 0 | 90.0 % |
| `fileSystemEncoding.test` | Encodings | 1 | 0 | 1 | 0 | 0 | 0.0 % |
| `foreach.test` | Control flow and procs | 43 | 42 | 1 | 0 | 0 | 97.7 % |
| `get.test` | Commands and variables | 6 | 5 | 1 | 0 | 0 | 83.3 % |
| `httpold.test` | Sockets and HTTP | 32 | 31 | 0 | 1 | 0 | 96.9 % |
| `incr-old.test` | Commands and variables | 14 | 13 | 1 | 0 | 0 | 92.9 % |
| `list.test` | Lists and dicts | 78 | 77 | 1 | 0 | 0 | 98.7 % |
| `lset.test` | Lists and dicts | 88 | 87 | 1 | 0 | 0 | 98.9 % |
| `misc.test` | Commands and variables | 2 | 1 | 1 | 0 | 0 | 50.0 % |
| `nre.test` | Parser and bytecode | 5 | 4 | 1 | 0 | 0 | 80.0 % |
| `parseOld.test` | Parser and bytecode | 155 | 154 | 1 | 0 | 0 | 99.4 % |
| `regexp.test` | Regular expressions | 241 | 240 | 1 | 0 | 0 | 99.6 % |
| `rename.test` | Commands and variables | 11 | 10 | 1 | 0 | 0 | 90.9 % |
| `split.test` | Strings | 17 | 16 | 1 | 0 | 0 | 94.1 % |
| `timer.test` | Events, timers, and threads | 54 | 53 | 1 | 0 | 0 | 98.1 % |
| `aaa_exit.test` | Control flow and procs | 2 | 2 | 0 | 0 | 0 | 100.0 % |
| `assemble.test` | Parser and bytecode | 0 | 0 | 0 | 0 | 0 | - |
| `assocd.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `async.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `case.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 100.0 % |
| `chan.test` | Channels | 41 | 41 | 0 | 0 | 0 | 100.0 % |
| `cmdInfo.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `compExpr-old.test` | Expressions and math | 183 | 183 | 0 | 0 | 0 | 100.0 % |
| `compExpr.test` | Expressions and math | 76 | 76 | 0 | 0 | 0 | 100.0 % |
| `concat.test` | Commands and variables | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `coroutine.test` | Control flow and procs | 56 | 56 | 0 | 0 | 0 | 100.0 % |
| `dcall.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `dstring.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `encoding.test` | Encodings | 83 | 83 | 0 | 0 | 0 | 100.0 % |
| `eval.test` | Commands and variables | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `for-old.test` | Control flow and procs | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `for.test` | Control flow and procs | 64 | 64 | 0 | 0 | 0 | 100.0 % |
| `http.test` | Sockets and HTTP | 73 | 73 | 0 | 0 | 0 | 100.0 % |
| `httpPipeline.test` | Sockets and HTTP | 0 | 0 | 0 | 0 | 0 | - |
| `if-old.test` | Control flow and procs | 33 | 33 | 0 | 0 | 0 | 100.0 % |
| `if.test` | Control flow and procs | 73 | 73 | 0 | 0 | 0 | 100.0 % |
| `indexObj.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `iogt.test` | Channels | 0 | 0 | 0 | 0 | 0 | - |
| `join.test` | Strings | 10 | 10 | 0 | 0 | 0 | 100.0 % |
| `link.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `linsert.test` | Lists and dicts | 28 | 28 | 0 | 0 | 0 | 100.0 % |
| `listObj.test` | C API of Tcl | 42 | 42 | 0 | 0 | 0 | 100.0 % |
| `llength.test` | Lists and dicts | 6 | 6 | 0 | 0 | 0 | 100.0 % |
| `lmap.test` | Control flow and procs | 66 | 66 | 0 | 0 | 0 | 100.0 % |
| `lrange.test` | Lists and dicts | 32 | 32 | 0 | 0 | 0 | 100.0 % |
| `lrepeat.test` | Lists and dicts | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `lreplace.test` | Lists and dicts | 1,787 | 1,787 | 0 | 0 | 0 | 100.0 % |
| `lsetComp.test` | Lists and dicts | 19 | 19 | 0 | 0 | 0 | 100.0 % |
| `macOSXFCmd.test` | Files and paths | 0 | 0 | 0 | 0 | 0 | - |
| `macOSXLoad.test` | Packages and loading | 0 | 0 | 0 | 0 | 0 | - |
| `notify.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `obj.test` | C API of Tcl | 3 | 3 | 0 | 0 | 0 | 100.0 % |
| `opt.test` | Packages and loading | 31 | 31 | 0 | 0 | 0 | 100.0 % |
| `parseExpr.test` | Expressions and math | 67 | 67 | 0 | 0 | 0 | 100.0 % |
| `pid.test` | Processes and environment | 5 | 5 | 0 | 0 | 0 | 100.0 % |
| `pkgMkIndex.test` | Packages and loading | 25 | 25 | 0 | 0 | 0 | 100.0 % |
| `pwd.test` | Files and paths | 3 | 3 | 0 | 0 | 0 | 100.0 % |
| `registry.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `resolver.test` | Namespaces and objects | 0 | 0 | 0 | 0 | 0 | - |
| `result.test` | Commands and variables | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `scan.test` | Strings | 180 | 180 | 0 | 0 | 0 | 100.0 % |
| `security.test` | Interpreters and safety | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `string.test` | Strings | 1,248 | 1,248 | 0 | 0 | 0 | 100.0 % |
| `stringComp.test` | Strings | 278 | 278 | 0 | 0 | 0 | 100.0 % |
| `stringObj.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `thread.test` | Events, timers, and threads | 18 | 18 | 0 | 0 | 0 | 100.0 % |
| `tm.test` | Packages and loading | 21 | 21 | 0 | 0 | 0 | 100.0 % |
| `unixFile.test` | Files and paths | 0 | 0 | 0 | 0 | 0 | - |
| `unixForkEvent.test` | Processes and environment | 0 | 0 | 0 | 0 | 0 | - |
| `unixNotfy.test` | Events, timers, and threads | 2 | 2 | 0 | 0 | 0 | 100.0 % |
| `unknown.test` | Commands and variables | 7 | 7 | 0 | 0 | 0 | 100.0 % |
| `while-old.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 100.0 % |
| `while.test` | Control flow and procs | 46 | 46 | 0 | 0 | 0 | 100.0 % |
| `winConsole.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `winDde.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `winFCmd.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `winFile.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `winNotify.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `winPipe.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `winTime.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |

## Each test

[The suite results](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite.md) list each test that does not pass, with its result and the rule of its bucket. [suite-tests.tsv](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite-tests.tsv) has one line for each test.

The [issues with the label `area: Compatibility`](https://github.com/beetlebugorg/ztcl/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22area%3A%20Compatibility%22) track the work on the open tests.

## Run the suite

The repository has no copy of the tests. `tools/suite.sh` fetches the Tcl source at the tag `core-8-6-16`. Build the suite runner, then run all files:

```sh
zig build -Doptimize=ReleaseSafe suite-runner
tools/suite.sh -a -r zig-out/bin/ztcl-suite
```

To make this page again, run `tools/suite-run.sh`. It runs the suite with and without the JIT, and then runs `tools/suite-md.py` and `tools/compat-md.py`.
