# Compatibility

ztcl runs the test suite of Tcl 8.6.16: 152 files with 47,133 tests. The run is from 2026-12-10, at commit `aabd2983`. 6,651 of the tests do not apply to ztcl. Of the 40,482 tests that apply, 39,718 pass (98.1 %) and 764 are open.

A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.

## Totals

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 47,133 | 100 % |
| Tests that apply | 40,482 | 85.9 % |
| Pass | 39,718 | 84.3 % |
| Open | 764 | 1.6 % |
| Do not apply | 6,651 | 14.1 % |

## What each result means

| Result | Applies | Meaning | Tests |
|---|---|---|--:|
| Pass | Yes | The test passes. | 39,718 |
| Bug | Yes | A bug in ztcl. | 426 |
| Missing feature | Yes | ztcl does not have the command or the option yet. | 304 |
| Message differs | Yes | The error message or the `-errorcode` differs from Tcl. | 34 |
| Tcl internals | No | The test needs a C test command or the memory debugger of the Tcl test binary. | 3,168 |
| Skipped by tclsh too | No | tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`. | 2,251 |
| Other platform | No | The test is for Windows or macOS, or needs a property of the host. | 738 |
| Absent by design | No | The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler. | 494 |

## Open tests by area

Each test file has one area in `tools/suite/suite-areas.tsv`. The table has the areas with the lowest pass rate first.

| Area | Files | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| Packages and loading | 12 | 813 | 635 | 5 | 165 | 8 | 78.1 % |
| Processes and environment | 6 | 152 | 119 | 33 | 0 | 0 | 78.3 % |
| Interpreters and safety | 4 | 438 | 345 | 49 | 39 | 5 | 78.8 % |
| Sockets and HTTP | 5 | 311 | 263 | 4 | 43 | 1 | 84.6 % |
| Binary and compression | 2 | 710 | 640 | 62 | 1 | 7 | 90.1 % |
| Files and paths | 9 | 578 | 539 | 35 | 0 | 4 | 93.3 % |
| Commands and variables | 22 | 1,648 | 1,569 | 70 | 9 | 0 | 95.2 % |
| Regular expressions | 3 | 1,435 | 1,378 | 14 | 43 | 0 | 96.0 % |
| Parser and bytecode | 10 | 681 | 657 | 21 | 0 | 3 | 96.5 % |
| Channels | 6 | 1,188 | 1,149 | 33 | 4 | 2 | 96.7 % |
| Control flow and procs | 16 | 705 | 687 | 16 | 0 | 2 | 97.4 % |
| Events, timers, and threads | 4 | 111 | 109 | 2 | 0 | 0 | 98.2 % |
| Encodings | 2 | 84 | 83 | 1 | 0 | 0 | 98.8 % |
| Namespaces and objects | 5 | 781 | 772 | 8 | 0 | 1 | 98.8 % |
| C API of Tcl | 12 | 2,192 | 2,175 | 17 | 0 | 0 | 99.2 % |
| Lists and dicts | 12 | 2,731 | 2,715 | 16 | 0 | 0 | 99.4 % |
| Strings | 7 | 2,134 | 2,124 | 10 | 0 | 0 | 99.5 % |
| Expressions and math | 6 | 15,270 | 15,248 | 22 | 0 | 0 | 99.9 % |
| Time and clock | 1 | 8,520 | 8,511 | 8 | 0 | 1 | 99.9 % |
| Windows only | 8 | 0 | 0 | 0 | 0 | 0 | - |

## Open tests by file

The table has the files with the lowest pass rate first, so the worst file is at the top. A file with no test that applies has a dash in the column Pass % and comes last.

| File | Area | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|---|--:|--:|--:|--:|--:|--:|
| `http11.test` | Sockets and HTTP | 42 | 0 | 0 | 42 | 0 | 0.0 % |
| `config.test` | Commands and variables | 9 | 0 | 0 | 9 | 0 | 0.0 % |
| `load.test` | Packages and loading | 8 | 0 | 0 | 0 | 8 | 0.0 % |
| `fileSystemEncoding.test` | Encodings | 1 | 0 | 1 | 0 | 0 | 0.0 % |
| `tcltest.test` | Packages and loading | 159 | 2 | 0 | 157 | 0 | 1.3 % |
| `zlib.test` | Binary and compression | 72 | 13 | 52 | 1 | 6 | 18.1 % |
| `safe-stock.test` | Interpreters and safety | 4 | 1 | 0 | 3 | 0 | 25.0 % |
| `stack.test` | Parser and bytecode | 3 | 1 | 2 | 0 | 0 | 33.3 % |
| `main.test` | Processes and environment | 31 | 14 | 17 | 0 | 0 | 45.2 % |
| `env.test` | Processes and environment | 19 | 9 | 10 | 0 | 0 | 47.4 % |
| `unixInit.test` | Processes and environment | 6 | 3 | 3 | 0 | 0 | 50.0 % |
| `misc.test` | Commands and variables | 2 | 1 | 1 | 0 | 0 | 50.0 % |
| `safe.test` | Interpreters and safety | 94 | 64 | 0 | 30 | 0 | 68.1 % |
| `tailcall.test` | Control flow and procs | 29 | 20 | 7 | 0 | 2 | 69.0 % |
| `unixFCmd.test` | Files and paths | 29 | 23 | 4 | 0 | 2 | 79.3 % |
| `interp.test` | Interpreters and safety | 339 | 279 | 49 | 6 | 5 | 82.3 % |
| `info.test` | Commands and variables | 263 | 234 | 29 | 0 | 0 | 89.0 % |
| `fileName.test` | Files and paths | 117 | 105 | 12 | 0 | 0 | 89.7 % |
| `rename.test` | Commands and variables | 11 | 10 | 1 | 0 | 0 | 90.9 % |
| `fileSystem.test` | Files and paths | 78 | 71 | 7 | 0 | 0 | 91.0 % |
| `init.test` | Packages and loading | 36 | 33 | 3 | 0 | 0 | 91.7 % |
| `proc-old.test` | Control flow and procs | 74 | 68 | 6 | 0 | 0 | 91.9 % |
| `var.test` | Commands and variables | 90 | 83 | 7 | 0 | 0 | 92.2 % |
| `msgcat.test` | Packages and loading | 109 | 101 | 0 | 8 | 0 | 92.7 % |
| `trace.test` | Commands and variables | 278 | 258 | 20 | 0 | 0 | 92.8 % |
| `basic.test` | Parser and bytecode | 112 | 104 | 5 | 0 | 3 | 92.9 % |
| `split.test` | Strings | 17 | 16 | 1 | 0 | 0 | 94.1 % |
| `cmdAH.test` | Files and paths | 139 | 131 | 8 | 0 | 0 | 94.2 % |
| `reg.test` | Regular expressions | 1,015 | 959 | 13 | 43 | 0 | 94.5 % |
| `event.test` | Events, timers, and threads | 37 | 35 | 2 | 0 | 0 | 94.6 % |
| `upvar.test` | Commands and variables | 57 | 54 | 3 | 0 | 0 | 94.7 % |
| `execute.test` | Parser and bytecode | 77 | 73 | 4 | 0 | 0 | 94.8 % |
| `utf.test` | Strings | 144 | 137 | 7 | 0 | 0 | 95.1 % |
| `io.test` | Channels | 443 | 423 | 17 | 2 | 1 | 95.5 % |
| `parse.test` | Parser and bytecode | 119 | 114 | 5 | 0 | 0 | 95.8 % |
| `chanio.test` | Channels | 389 | 375 | 11 | 2 | 1 | 96.4 % |
| `exec.test` | Processes and environment | 91 | 88 | 3 | 0 | 0 | 96.7 % |
| `history.test` | Commands and variables | 62 | 60 | 2 | 0 | 0 | 96.8 % |
| `subst.test` | Parser and bytecode | 62 | 60 | 2 | 0 | 0 | 96.8 % |
| `fCmd.test` | Files and paths | 189 | 183 | 4 | 0 | 2 | 96.8 % |
| `httpold.test` | Sockets and HTTP | 32 | 31 | 0 | 1 | 0 | 96.9 % |
| `socket.test` | Sockets and HTTP | 164 | 159 | 4 | 0 | 1 | 97.0 % |
| `namespace.test` | Namespaces and objects | 309 | 300 | 8 | 0 | 1 | 97.1 % |
| `lindex.test` | Lists and dicts | 83 | 81 | 2 | 0 | 0 | 97.6 % |
| `foreach.test` | Control flow and procs | 43 | 42 | 1 | 0 | 0 | 97.7 % |
| `append.test` | Commands and variables | 45 | 44 | 1 | 0 | 0 | 97.8 % |
| `cmdIL.test` | Lists and dicts | 140 | 137 | 3 | 0 | 0 | 97.9 % |
| `dict.test` | Lists and dicts | 340 | 333 | 7 | 0 | 0 | 97.9 % |
| `compile.test` | Parser and bytecode | 98 | 96 | 2 | 0 | 0 | 98.0 % |
| `switch.test` | Control flow and procs | 113 | 111 | 2 | 0 | 0 | 98.2 % |
| `uplevel.test` | Commands and variables | 57 | 56 | 1 | 0 | 0 | 98.2 % |
| `binary.test` | Binary and compression | 638 | 627 | 10 | 0 | 1 | 98.3 % |
| `lsearch.test` | Lists and dicts | 118 | 116 | 2 | 0 | 0 | 98.3 % |
| `ioCmd.test` | Channels | 246 | 242 | 4 | 0 | 0 | 98.4 % |
| `ioTrans.test` | Channels | 69 | 68 | 1 | 0 | 0 | 98.6 % |
| `expr-old.test` | Expressions and math | 444 | 438 | 6 | 0 | 0 | 98.6 % |
| `set-old.test` | Commands and variables | 153 | 151 | 2 | 0 | 0 | 98.7 % |
| `list.test` | Lists and dicts | 78 | 77 | 1 | 0 | 0 | 98.7 % |
| `lset.test` | Lists and dicts | 88 | 87 | 1 | 0 | 0 | 98.9 % |
| `error.test` | Commands and variables | 309 | 306 | 3 | 0 | 0 | 99.0 % |
| `util.test` | C API of Tcl | 2,147 | 2,130 | 17 | 0 | 0 | 99.2 % |
| `format.test` | Strings | 257 | 255 | 2 | 0 | 0 | 99.2 % |
| `parseOld.test` | Parser and bytecode | 155 | 154 | 1 | 0 | 0 | 99.4 % |
| `package.test` | Packages and loading | 402 | 400 | 2 | 0 | 0 | 99.5 % |
| `regexp.test` | Regular expressions | 241 | 240 | 1 | 0 | 0 | 99.6 % |
| `mathop.test` | Expressions and math | 349 | 348 | 1 | 0 | 0 | 99.7 % |
| `expr.test` | Expressions and math | 14,151 | 14,136 | 15 | 0 | 0 | 99.9 % |
| `clock.test` | Time and clock | 8,520 | 8,511 | 8 | 0 | 1 | 99.9 % |
| `aaa_exit.test` | Control flow and procs | 2 | 2 | 0 | 0 | 0 | 100.0 % |
| `appendComp.test` | Commands and variables | 43 | 43 | 0 | 0 | 0 | 100.0 % |
| `apply.test` | Control flow and procs | 38 | 38 | 0 | 0 | 0 | 100.0 % |
| `autoMkindex.test` | Packages and loading | 10 | 10 | 0 | 0 | 0 | 100.0 % |
| `case.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 100.0 % |
| `chan.test` | Channels | 41 | 41 | 0 | 0 | 0 | 100.0 % |
| `cmdMZ.test` | Commands and variables | 91 | 91 | 0 | 0 | 0 | 100.0 % |
| `compExpr-old.test` | Expressions and math | 183 | 183 | 0 | 0 | 0 | 100.0 % |
| `compExpr.test` | Expressions and math | 76 | 76 | 0 | 0 | 0 | 100.0 % |
| `concat.test` | Commands and variables | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `coroutine.test` | Control flow and procs | 56 | 56 | 0 | 0 | 0 | 100.0 % |
| `encoding.test` | Encodings | 83 | 83 | 0 | 0 | 0 | 100.0 % |
| `eval.test` | Commands and variables | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `for-old.test` | Control flow and procs | 9 | 9 | 0 | 0 | 0 | 100.0 % |
| `for.test` | Control flow and procs | 64 | 64 | 0 | 0 | 0 | 100.0 % |
| `get.test` | Commands and variables | 6 | 6 | 0 | 0 | 0 | 100.0 % |
| `http.test` | Sockets and HTTP | 73 | 73 | 0 | 0 | 0 | 100.0 % |
| `if-old.test` | Control flow and procs | 33 | 33 | 0 | 0 | 0 | 100.0 % |
| `if.test` | Control flow and procs | 73 | 73 | 0 | 0 | 0 | 100.0 % |
| `incr-old.test` | Commands and variables | 14 | 14 | 0 | 0 | 0 | 100.0 % |
| `incr.test` | Commands and variables | 66 | 66 | 0 | 0 | 0 | 100.0 % |
| `join.test` | Strings | 10 | 10 | 0 | 0 | 0 | 100.0 % |
| `linsert.test` | Lists and dicts | 28 | 28 | 0 | 0 | 0 | 100.0 % |
| `listObj.test` | C API of Tcl | 42 | 42 | 0 | 0 | 0 | 100.0 % |
| `llength.test` | Lists and dicts | 6 | 6 | 0 | 0 | 0 | 100.0 % |
| `lmap.test` | Control flow and procs | 66 | 66 | 0 | 0 | 0 | 100.0 % |
| `lrange.test` | Lists and dicts | 32 | 32 | 0 | 0 | 0 | 100.0 % |
| `lrepeat.test` | Lists and dicts | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `lreplace.test` | Lists and dicts | 1,787 | 1,787 | 0 | 0 | 0 | 100.0 % |
| `lsetComp.test` | Lists and dicts | 19 | 19 | 0 | 0 | 0 | 100.0 % |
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
| `proc.test` | Control flow and procs | 29 | 29 | 0 | 0 | 0 | 100.0 % |
| `pwd.test` | Files and paths | 3 | 3 | 0 | 0 | 0 | 100.0 % |
| `regexpComp.test` | Regular expressions | 179 | 179 | 0 | 0 | 0 | 100.0 % |
| `result.test` | Commands and variables | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `scan.test` | Strings | 180 | 180 | 0 | 0 | 0 | 100.0 % |
| `security.test` | Interpreters and safety | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `set.test` | Commands and variables | 63 | 63 | 0 | 0 | 0 | 100.0 % |
| `source.test` | Files and paths | 23 | 23 | 0 | 0 | 0 | 100.0 % |
| `string.test` | Strings | 1,248 | 1,248 | 0 | 0 | 0 | 100.0 % |
| `stringComp.test` | Strings | 278 | 278 | 0 | 0 | 0 | 100.0 % |
| `thread.test` | Events, timers, and threads | 18 | 18 | 0 | 0 | 0 | 100.0 % |
| `timer.test` | Events, timers, and threads | 54 | 54 | 0 | 0 | 0 | 100.0 % |
| `tm.test` | Packages and loading | 21 | 21 | 0 | 0 | 0 | 100.0 % |
| `unixNotfy.test` | Events, timers, and threads | 2 | 2 | 0 | 0 | 0 | 100.0 % |
| `unknown.test` | Commands and variables | 7 | 7 | 0 | 0 | 0 | 100.0 % |
| `unload.test` | Packages and loading | 7 | 7 | 0 | 0 | 0 | 100.0 % |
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
