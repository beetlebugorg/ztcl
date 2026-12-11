# Compatibility

ztcl runs the test suite of Tcl 8.6.16: 152 files with 47,133 tests. The run is from 2026-12-11, at commit `082fb630`. 6,639 of the tests do not apply to ztcl. Of the 40,494 tests that apply, 40,127 pass (99.1 %) and 367 are open.

A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.

## Totals

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 47,133 | 100 % |
| Tests that apply | 40,494 | 85.9 % |
| Pass | 40,127 | 85.1 % |
| Open | 367 | 0.8 % |
| Do not apply | 6,639 | 14.1 % |

## What each result means

| Result | Applies | Meaning | Tests |
|---|---|---|--:|
| Pass | Yes | The test passes. | 40,127 |
| Bug | Yes | A bug in ztcl. | 189 |
| Missing feature | Yes | ztcl does not have the command or the option yet. | 148 |
| Message differs | Yes | The error message or the `-errorcode` differs from Tcl. | 30 |
| Tcl internals | No | The test needs a C test command or the memory debugger of the Tcl test binary. | 3,168 |
| Skipped by tclsh too | No | tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`. | 2,251 |
| Other platform | No | The test is for Windows or macOS, or needs a property of the host. | 729 |
| Absent by design | No | The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler. | 491 |

## Open tests by area

Each test file has one area in `tools/suite/suite-areas.tsv`. The table has the areas with the lowest pass rate first.

| Area | Files | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| Packages and loading | 12 | 813 | 686 | 2 | 117 | 8 | 84.4 % |
| Interpreters and safety | 4 | 438 | 373 | 30 | 30 | 5 | 85.2 % |
| Binary and compression | 2 | 710 | 652 | 51 | 0 | 7 | 91.8 % |
| Commands and variables | 22 | 1,648 | 1,610 | 38 | 0 | 0 | 97.7 % |
| Files and paths | 9 | 578 | 565 | 9 | 0 | 4 | 97.8 % |
| Parser and bytecode | 10 | 681 | 668 | 13 | 0 | 0 | 98.1 % |
| Events, timers, and threads | 4 | 111 | 109 | 2 | 0 | 0 | 98.2 % |
| Control flow and procs | 16 | 705 | 693 | 10 | 0 | 2 | 98.3 % |
| Processes and environment | 6 | 155 | 153 | 2 | 0 | 0 | 98.7 % |
| Encodings | 2 | 84 | 83 | 1 | 0 | 0 | 98.8 % |
| Channels | 6 | 1,188 | 1,180 | 6 | 0 | 2 | 99.3 % |
| Sockets and HTTP | 5 | 320 | 318 | 0 | 1 | 1 | 99.4 % |
| Regular expressions | 3 | 1,435 | 1,429 | 6 | 0 | 0 | 99.6 % |
| Lists and dicts | 12 | 2,731 | 2,723 | 8 | 0 | 0 | 99.7 % |
| Namespaces and objects | 5 | 781 | 780 | 1 | 0 | 0 | 99.9 % |
| Strings | 7 | 2,134 | 2,132 | 2 | 0 | 0 | 99.9 % |
| Expressions and math | 6 | 15,270 | 15,263 | 7 | 0 | 0 | 100.0 % |
| C API of Tcl | 12 | 2,192 | 2,191 | 1 | 0 | 0 | 100.0 % |
| Time and clock | 1 | 8,520 | 8,519 | 0 | 0 | 1 | 100.0 % |
| Windows only | 8 | 0 | 0 | 0 | 0 | 0 | - |

## Open tests by file

The table has the files with the lowest pass rate first, so the worst file is at the top. A file with no test that applies has a dash in the column Pass % and comes last.

| File | Area | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|---|--:|--:|--:|--:|--:|--:|
| `load.test` | Packages and loading | 8 | 0 | 0 | 0 | 8 | 0.0 % |
| `fileSystemEncoding.test` | Encodings | 1 | 0 | 1 | 0 | 0 | 0.0 % |
| `zlib.test` | Binary and compression | 72 | 16 | 50 | 0 | 6 | 22.2 % |
| `safe-stock.test` | Interpreters and safety | 4 | 1 | 0 | 3 | 0 | 25.0 % |
| `tcltest.test` | Packages and loading | 159 | 42 | 0 | 117 | 0 | 26.4 % |
| `stack.test` | Parser and bytecode | 3 | 1 | 2 | 0 | 0 | 33.3 % |
| `misc.test` | Commands and variables | 2 | 1 | 1 | 0 | 0 | 50.0 % |
| `tailcall.test` | Control flow and procs | 29 | 20 | 7 | 0 | 2 | 69.0 % |
| `safe.test` | Interpreters and safety | 94 | 67 | 0 | 27 | 0 | 71.3 % |
| `unixInit.test` | Processes and environment | 6 | 5 | 1 | 0 | 0 | 83.3 % |
| `unixFCmd.test` | Files and paths | 29 | 25 | 2 | 0 | 2 | 86.2 % |
| `interp.test` | Interpreters and safety | 339 | 304 | 30 | 0 | 5 | 89.7 % |
| `rename.test` | Commands and variables | 11 | 10 | 1 | 0 | 0 | 90.9 % |
| `info.test` | Commands and variables | 263 | 247 | 16 | 0 | 0 | 93.9 % |
| `event.test` | Events, timers, and threads | 37 | 35 | 2 | 0 | 0 | 94.6 % |
| `execute.test` | Parser and bytecode | 77 | 73 | 4 | 0 | 0 | 94.8 % |
| `trace.test` | Commands and variables | 278 | 267 | 11 | 0 | 0 | 96.0 % |
| `parse.test` | Parser and bytecode | 119 | 115 | 4 | 0 | 0 | 96.6 % |
| `history.test` | Commands and variables | 62 | 60 | 2 | 0 | 0 | 96.8 % |
| `fCmd.test` | Files and paths | 189 | 183 | 4 | 0 | 2 | 96.8 % |
| `httpold.test` | Sockets and HTTP | 32 | 31 | 0 | 1 | 0 | 96.9 % |
| `init.test` | Packages and loading | 36 | 35 | 1 | 0 | 0 | 97.2 % |
| `fileSystem.test` | Files and paths | 78 | 76 | 2 | 0 | 0 | 97.4 % |
| `lindex.test` | Lists and dicts | 83 | 81 | 2 | 0 | 0 | 97.6 % |
| `foreach.test` | Control flow and procs | 43 | 42 | 1 | 0 | 0 | 97.7 % |
| `append.test` | Commands and variables | 45 | 44 | 1 | 0 | 0 | 97.8 % |
| `cmdIL.test` | Lists and dicts | 140 | 137 | 3 | 0 | 0 | 97.9 % |
| `compile.test` | Parser and bytecode | 98 | 96 | 2 | 0 | 0 | 98.0 % |
| `switch.test` | Control flow and procs | 113 | 111 | 2 | 0 | 0 | 98.2 % |
| `uplevel.test` | Commands and variables | 57 | 56 | 1 | 0 | 0 | 98.2 % |
| `lsearch.test` | Lists and dicts | 118 | 116 | 2 | 0 | 0 | 98.3 % |
| `ioTrans.test` | Channels | 69 | 68 | 1 | 0 | 0 | 98.6 % |
| `set-old.test` | Commands and variables | 153 | 151 | 2 | 0 | 0 | 98.7 % |
| `lset.test` | Lists and dicts | 88 | 87 | 1 | 0 | 0 | 98.9 % |
| `exec.test` | Processes and environment | 91 | 90 | 1 | 0 | 0 | 98.9 % |
| `error.test` | Commands and variables | 309 | 306 | 3 | 0 | 0 | 99.0 % |
| `io.test` | Channels | 443 | 439 | 2 | 0 | 2 | 99.1 % |
| `fileName.test` | Files and paths | 117 | 116 | 1 | 0 | 0 | 99.1 % |
| `ioCmd.test` | Channels | 246 | 244 | 2 | 0 | 0 | 99.2 % |
| `format.test` | Strings | 257 | 255 | 2 | 0 | 0 | 99.2 % |
| `expr-old.test` | Expressions and math | 444 | 441 | 3 | 0 | 0 | 99.3 % |
| `parseOld.test` | Parser and bytecode | 155 | 154 | 1 | 0 | 0 | 99.4 % |
| `socket.test` | Sockets and HTTP | 173 | 172 | 0 | 0 | 1 | 99.4 % |
| `reg.test` | Regular expressions | 1,015 | 1,010 | 5 | 0 | 0 | 99.5 % |
| `regexp.test` | Regular expressions | 241 | 240 | 1 | 0 | 0 | 99.6 % |
| `namespace.test` | Namespaces and objects | 309 | 308 | 1 | 0 | 0 | 99.7 % |
| `binary.test` | Binary and compression | 638 | 636 | 1 | 0 | 1 | 99.7 % |
| `mathop.test` | Expressions and math | 349 | 348 | 1 | 0 | 0 | 99.7 % |
| `chanio.test` | Channels | 389 | 388 | 1 | 0 | 0 | 99.7 % |
| `package.test` | Packages and loading | 402 | 401 | 1 | 0 | 0 | 99.8 % |
| `util.test` | C API of Tcl | 2,147 | 2,146 | 1 | 0 | 0 | 100.0 % |
| `expr.test` | Expressions and math | 14,151 | 14,148 | 3 | 0 | 0 | 100.0 % |
| `clock.test` | Time and clock | 8,520 | 8,519 | 0 | 0 | 1 | 100.0 % |
| `aaa_exit.test` | Control flow and procs | 2 | 2 | 0 | 0 | 0 | 100.0 % |
| `appendComp.test` | Commands and variables | 43 | 43 | 0 | 0 | 0 | 100.0 % |
| `apply.test` | Control flow and procs | 38 | 38 | 0 | 0 | 0 | 100.0 % |
| `autoMkindex.test` | Packages and loading | 10 | 10 | 0 | 0 | 0 | 100.0 % |
| `basic.test` | Parser and bytecode | 112 | 112 | 0 | 0 | 0 | 100.0 % |
| `case.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 100.0 % |
| `chan.test` | Channels | 41 | 41 | 0 | 0 | 0 | 100.0 % |
| `cmdAH.test` | Files and paths | 139 | 139 | 0 | 0 | 0 | 100.0 % |
| `cmdMZ.test` | Commands and variables | 91 | 91 | 0 | 0 | 0 | 100.0 % |
| `compExpr-old.test` | Expressions and math | 183 | 183 | 0 | 0 | 0 | 100.0 % |
| `compExpr.test` | Expressions and math | 76 | 76 | 0 | 0 | 0 | 100.0 % |
| `concat.test` | Commands and variables | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `config.test` | Commands and variables | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `coroutine.test` | Control flow and procs | 56 | 56 | 0 | 0 | 0 | 100.0 % |
| `dict.test` | Lists and dicts | 340 | 340 | 0 | 0 | 0 | 100.0 % |
| `encoding.test` | Encodings | 83 | 83 | 0 | 0 | 0 | 100.0 % |
| `env.test` | Processes and environment | 22 | 22 | 0 | 0 | 0 | 100.0 % |
| `eval.test` | Commands and variables | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `for-old.test` | Control flow and procs | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `for.test` | Control flow and procs | 64 | 64 | 0 | 0 | 0 | 100.0 % |
| `get.test` | Commands and variables | 6 | 6 | 0 | 0 | 0 | 100.0 % |
| `http.test` | Sockets and HTTP | 73 | 73 | 0 | 0 | 0 | 100.0 % |
| `http11.test` | Sockets and HTTP | 42 | 42 | 0 | 0 | 0 | 100.0 % |
| `if-old.test` | Control flow and procs | 33 | 33 | 0 | 0 | 0 | 100.0 % |
| `if.test` | Control flow and procs | 73 | 73 | 0 | 0 | 0 | 100.0 % |
| `incr-old.test` | Commands and variables | 14 | 14 | 0 | 0 | 0 | 100.0 % |
| `incr.test` | Commands and variables | 66 | 66 | 0 | 0 | 0 | 100.0 % |
| `join.test` | Strings | 10 | 10 | 0 | 0 | 0 | 100.0 % |
| `linsert.test` | Lists and dicts | 28 | 28 | 0 | 0 | 0 | 100.0 % |
| `list.test` | Lists and dicts | 78 | 78 | 0 | 0 | 0 | 100.0 % |
| `listObj.test` | C API of Tcl | 42 | 42 | 0 | 0 | 0 | 100.0 % |
| `llength.test` | Lists and dicts | 6 | 6 | 0 | 0 | 0 | 100.0 % |
| `lmap.test` | Control flow and procs | 66 | 66 | 0 | 0 | 0 | 100.0 % |
| `lrange.test` | Lists and dicts | 32 | 32 | 0 | 0 | 0 | 100.0 % |
| `lrepeat.test` | Lists and dicts | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `lreplace.test` | Lists and dicts | 1,787 | 1,787 | 0 | 0 | 0 | 100.0 % |
| `lsetComp.test` | Lists and dicts | 19 | 19 | 0 | 0 | 0 | 100.0 % |
| `main.test` | Processes and environment | 31 | 31 | 0 | 0 | 0 | 100.0 % |
| `msgcat.test` | Packages and loading | 109 | 109 | 0 | 0 | 0 | 100.0 % |
| `namespace-old.test` | Namespaces and objects | 126 | 126 | 0 | 0 | 0 | 100.0 % |
| `nre.test` | Parser and bytecode | 5 | 5 | 0 | 0 | 0 | 100.0 % |
| `obj.test` | C API of Tcl | 3 | 3 | 0 | 0 | 0 | 100.0 % |
| `oo.test` | Namespaces and objects | 289 | 289 | 0 | 0 | 0 | 100.0 % |
| `ooNext2.test` | Namespaces and objects | 57 | 57 | 0 | 0 | 0 | 100.0 % |
| `opt.test` | Packages and loading | 31 | 31 | 0 | 0 | 0 | 100.0 % |
| `parseExpr.test` | Expressions and math | 67 | 67 | 0 | 0 | 0 | 100.0 % |
| `pid.test` | Processes and environment | 5 | 5 | 0 | 0 | 0 | 100.0 % |
| `pkgMkIndex.test` | Packages and loading | 25 | 25 | 0 | 0 | 0 | 100.0 % |
| `platform.test` | Packages and loading | 5 | 5 | 0 | 0 | 0 | 100.0 % |
| `proc-old.test` | Control flow and procs | 74 | 74 | 0 | 0 | 0 | 100.0 % |
| `proc.test` | Control flow and procs | 29 | 29 | 0 | 0 | 0 | 100.0 % |
| `pwd.test` | Files and paths | 3 | 3 | 0 | 0 | 0 | 100.0 % |
| `regexpComp.test` | Regular expressions | 179 | 179 | 0 | 0 | 0 | 100.0 % |
| `result.test` | Commands and variables | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `scan.test` | Strings | 180 | 180 | 0 | 0 | 0 | 100.0 % |
| `security.test` | Interpreters and safety | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `set.test` | Commands and variables | 63 | 63 | 0 | 0 | 0 | 100.0 % |
| `source.test` | Files and paths | 23 | 23 | 0 | 0 | 0 | 100.0 % |
| `split.test` | Strings | 17 | 17 | 0 | 0 | 0 | 100.0 % |
| `string.test` | Strings | 1,248 | 1,248 | 0 | 0 | 0 | 100.0 % |
| `stringComp.test` | Strings | 278 | 278 | 0 | 0 | 0 | 100.0 % |
| `subst.test` | Parser and bytecode | 62 | 62 | 0 | 0 | 0 | 100.0 % |
| `thread.test` | Events, timers, and threads | 18 | 18 | 0 | 0 | 0 | 100.0 % |
| `timer.test` | Events, timers, and threads | 54 | 54 | 0 | 0 | 0 | 100.0 % |
| `tm.test` | Packages and loading | 21 | 21 | 0 | 0 | 0 | 100.0 % |
| `unixNotfy.test` | Events, timers, and threads | 2 | 2 | 0 | 0 | 0 | 100.0 % |
| `unknown.test` | Commands and variables | 7 | 7 | 0 | 0 | 0 | 100.0 % |
| `unload.test` | Packages and loading | 7 | 7 | 0 | 0 | 0 | 100.0 % |
| `upvar.test` | Commands and variables | 57 | 57 | 0 | 0 | 0 | 100.0 % |
| `utf.test` | Strings | 144 | 144 | 0 | 0 | 0 | 100.0 % |
| `var.test` | Commands and variables | 90 | 90 | 0 | 0 | 0 | 100.0 % |
| `while-old.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 100.0 % |
| `while.test` | Control flow and procs | 46 | 46 | 0 | 0 | 0 | 100.0 % |
| `word.test` | Parser and bytecode | 50 | 50 | 0 | 0 | 0 | 100.0 % |
| `assemble.test` | Parser and bytecode | 0 | 0 | 0 | 0 | 0 | - |
| `assocd.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `async.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `cmdInfo.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `dcall.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `dstring.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `httpPipeline.test` | Sockets and HTTP | 0 | 0 | 0 | 0 | 0 | - |
| `indexObj.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `iogt.test` | Channels | 0 | 0 | 0 | 0 | 0 | - |
| `link.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `macOSXFCmd.test` | Files and paths | 0 | 0 | 0 | 0 | 0 | - |
| `macOSXLoad.test` | Packages and loading | 0 | 0 | 0 | 0 | 0 | - |
| `notify.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `registry.test` | Windows only | 0 | 0 | 0 | 0 | 0 | - |
| `resolver.test` | Namespaces and objects | 0 | 0 | 0 | 0 | 0 | - |
| `stringObj.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | - |
| `unixFile.test` | Files and paths | 0 | 0 | 0 | 0 | 0 | - |
| `unixForkEvent.test` | Processes and environment | 0 | 0 | 0 | 0 | 0 | - |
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

The repository has no copy of the tests. `./dev suite run` fetches the Tcl source at the tag `core-8-6-16`. Build the suite runner, then run all files:

```sh
zig build -Doptimize=ReleaseSafe suite-runner
./dev suite run -all -j 0
```

To make this page again, run `./dev suite pages -run`. It runs the suite with and without the JIT, and then writes this page and the pages of the suite results.
