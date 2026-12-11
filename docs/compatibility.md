# Compatibility

ztcl runs the test suite of Tcl 8.6.16: 152 files with 47,133 tests. The run is from 2026-12-11, at commit `50096c1b`. 6,639 of the tests do not apply to ztcl. Of the 40,494 tests that apply, 40,223 pass (99.3 %) and 271 are open.

ztcl also runs the test suite of Tcl 9.1.0: 176 files with 61,912 tests. Of the 37,547 tests that apply, 35,354 pass (94.2 %). [Tcl 9.1.0](#tcl-910) has its totals and its files.

| Suite | Tests | Apply | Pass | Pass rate |
|---|--:|--:|--:|--:|
| Tcl 8.6.16 | 47,133 | 40,494 | 40,223 | 99.3 % |
| Tcl 9.1.0 | 61,912 | 37,547 | 35,354 | 94.2 % |

The pass rate is the count of the tests that pass, divided by the count of the tests that apply.

A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.

## Totals

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 47,133 | 100 % |
| Tests that apply | 40,494 | 85.9 % |
| Pass | 40,223 | 85.3 % |
| Open | 271 | 0.6 % |
| Do not apply | 6,639 | 14.1 % |

## What each result means

| Result | Applies | Meaning | Tests |
|---|---|---|--:|
| Pass | Yes | The test passes. | 40,223 |
| Bug | Yes | A bug in ztcl. | 116 |
| Missing feature | Yes | ztcl does not have the command or the option yet. | 144 |
| Message differs | Yes | The error message or the `-errorcode` differs from Tcl. | 11 |
| Tcl internals | No | The test needs a C test command or the memory debugger of the Tcl test binary. | 3,168 |
| Skipped by tclsh too | No | tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`. | 2,251 |
| Other platform | No | The test is for Windows or macOS, or needs a property of the host. | 729 |
| Absent by design | No | The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler. | 491 |

## Open tests by area

Each test file has one area in `tools/suite/suite-areas.tsv`. The table has the areas with the lowest pass rate first.

| Area | Files | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| Packages and loading | 12 | 813 | 695 | 1 | 117 | 0 | 85.5 % |
| Interpreters and safety | 4 | 438 | 394 | 13 | 26 | 5 | 90.0 % |
| Binary and compression | 2 | 710 | 688 | 22 | 0 | 0 | 96.9 % |
| Commands and variables | 22 | 1,648 | 1,617 | 31 | 0 | 0 | 98.1 % |
| Events, timers, and threads | 4 | 111 | 109 | 2 | 0 | 0 | 98.2 % |
| Files and paths | 9 | 578 | 569 | 7 | 0 | 2 | 98.4 % |
| Parser and bytecode | 10 | 681 | 671 | 10 | 0 | 0 | 98.5 % |
| Processes and environment | 6 | 155 | 153 | 2 | 0 | 0 | 98.7 % |
| Encodings | 2 | 84 | 83 | 1 | 0 | 0 | 98.8 % |
| Sockets and HTTP | 5 | 320 | 318 | 0 | 1 | 1 | 99.4 % |
| Control flow and procs | 16 | 705 | 702 | 1 | 0 | 2 | 99.6 % |
| Regular expressions | 3 | 1,435 | 1,429 | 6 | 0 | 0 | 99.6 % |
| Channels | 6 | 1,188 | 1,184 | 4 | 0 | 0 | 99.7 % |
| Lists and dicts | 12 | 2,731 | 2,725 | 6 | 0 | 0 | 99.8 % |
| Namespaces and objects | 5 | 781 | 780 | 1 | 0 | 0 | 99.9 % |
| Strings | 7 | 2,134 | 2,133 | 1 | 0 | 0 | 100.0 % |
| Expressions and math | 6 | 15,270 | 15,263 | 7 | 0 | 0 | 100.0 % |
| C API of Tcl | 12 | 2,192 | 2,191 | 1 | 0 | 0 | 100.0 % |
| Time and clock | 1 | 8,520 | 8,519 | 0 | 0 | 1 | 100.0 % |
| Windows only | 8 | 0 | 0 | 0 | 0 | 0 | - |

## Open tests by file

The table has the files with the lowest pass rate first, so the worst file is at the top. A file with no test that applies has a dash in the column Pass % and comes last.

| File | Area | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|---|--:|--:|--:|--:|--:|--:|
| `fileSystemEncoding.test` | Encodings | 1 | 0 | 1 | 0 | 0 | 0.0 % |
| `safe-stock.test` | Interpreters and safety | 4 | 1 | 0 | 3 | 0 | 25.0 % |
| `tcltest.test` | Packages and loading | 159 | 42 | 0 | 117 | 0 | 26.4 % |
| `misc.test` | Commands and variables | 2 | 1 | 1 | 0 | 0 | 50.0 % |
| `stack.test` | Parser and bytecode | 3 | 2 | 1 | 0 | 0 | 66.7 % |
| `zlib.test` | Binary and compression | 72 | 51 | 21 | 0 | 0 | 70.8 % |
| `safe.test` | Interpreters and safety | 94 | 71 | 0 | 23 | 0 | 75.5 % |
| `unixInit.test` | Processes and environment | 6 | 5 | 1 | 0 | 0 | 83.3 % |
| `rename.test` | Commands and variables | 11 | 10 | 1 | 0 | 0 | 90.9 % |
| `tailcall.test` | Control flow and procs | 29 | 27 | 0 | 0 | 2 | 93.1 % |
| `info.test` | Commands and variables | 263 | 247 | 16 | 0 | 0 | 93.9 % |
| `event.test` | Events, timers, and threads | 37 | 35 | 2 | 0 | 0 | 94.6 % |
| `interp.test` | Interpreters and safety | 339 | 321 | 13 | 0 | 5 | 94.7 % |
| `execute.test` | Parser and bytecode | 77 | 73 | 4 | 0 | 0 | 94.8 % |
| `parse.test` | Parser and bytecode | 119 | 115 | 4 | 0 | 0 | 96.6 % |
| `history.test` | Commands and variables | 62 | 60 | 2 | 0 | 0 | 96.8 % |
| `fCmd.test` | Files and paths | 189 | 183 | 4 | 0 | 2 | 96.8 % |
| `httpold.test` | Sockets and HTTP | 32 | 31 | 0 | 1 | 0 | 96.9 % |
| `fileSystem.test` | Files and paths | 78 | 76 | 2 | 0 | 0 | 97.4 % |
| `lindex.test` | Lists and dicts | 83 | 81 | 2 | 0 | 0 | 97.6 % |
| `foreach.test` | Control flow and procs | 43 | 42 | 1 | 0 | 0 | 97.7 % |
| `append.test` | Commands and variables | 45 | 44 | 1 | 0 | 0 | 97.8 % |
| `cmdIL.test` | Lists and dicts | 140 | 137 | 3 | 0 | 0 | 97.9 % |
| `uplevel.test` | Commands and variables | 57 | 56 | 1 | 0 | 0 | 98.2 % |
| `ioTrans.test` | Channels | 69 | 68 | 1 | 0 | 0 | 98.6 % |
| `trace.test` | Commands and variables | 278 | 274 | 4 | 0 | 0 | 98.6 % |
| `set-old.test` | Commands and variables | 153 | 151 | 2 | 0 | 0 | 98.7 % |
| `lset.test` | Lists and dicts | 88 | 87 | 1 | 0 | 0 | 98.9 % |
| `exec.test` | Processes and environment | 91 | 90 | 1 | 0 | 0 | 98.9 % |
| `error.test` | Commands and variables | 309 | 306 | 3 | 0 | 0 | 99.0 % |
| `fileName.test` | Files and paths | 117 | 116 | 1 | 0 | 0 | 99.1 % |
| `ioCmd.test` | Channels | 246 | 244 | 2 | 0 | 0 | 99.2 % |
| `expr-old.test` | Expressions and math | 444 | 441 | 3 | 0 | 0 | 99.3 % |
| `parseOld.test` | Parser and bytecode | 155 | 154 | 1 | 0 | 0 | 99.4 % |
| `socket.test` | Sockets and HTTP | 173 | 172 | 0 | 0 | 1 | 99.4 % |
| `reg.test` | Regular expressions | 1,015 | 1,010 | 5 | 0 | 0 | 99.5 % |
| `regexp.test` | Regular expressions | 241 | 240 | 1 | 0 | 0 | 99.6 % |
| `format.test` | Strings | 257 | 256 | 1 | 0 | 0 | 99.6 % |
| `namespace.test` | Namespaces and objects | 309 | 308 | 1 | 0 | 0 | 99.7 % |
| `mathop.test` | Expressions and math | 349 | 348 | 1 | 0 | 0 | 99.7 % |
| `package.test` | Packages and loading | 402 | 401 | 1 | 0 | 0 | 99.8 % |
| `io.test` | Channels | 443 | 442 | 1 | 0 | 0 | 99.8 % |
| `binary.test` | Binary and compression | 638 | 637 | 1 | 0 | 0 | 99.8 % |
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
| `chanio.test` | Channels | 389 | 389 | 0 | 0 | 0 | 100.0 % |
| `cmdAH.test` | Files and paths | 139 | 139 | 0 | 0 | 0 | 100.0 % |
| `cmdMZ.test` | Commands and variables | 91 | 91 | 0 | 0 | 0 | 100.0 % |
| `compExpr-old.test` | Expressions and math | 183 | 183 | 0 | 0 | 0 | 100.0 % |
| `compExpr.test` | Expressions and math | 76 | 76 | 0 | 0 | 0 | 100.0 % |
| `compile.test` | Parser and bytecode | 98 | 98 | 0 | 0 | 0 | 100.0 % |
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
| `init.test` | Packages and loading | 36 | 36 | 0 | 0 | 0 | 100.0 % |
| `join.test` | Strings | 10 | 10 | 0 | 0 | 0 | 100.0 % |
| `linsert.test` | Lists and dicts | 28 | 28 | 0 | 0 | 0 | 100.0 % |
| `list.test` | Lists and dicts | 78 | 78 | 0 | 0 | 0 | 100.0 % |
| `listObj.test` | C API of Tcl | 42 | 42 | 0 | 0 | 0 | 100.0 % |
| `llength.test` | Lists and dicts | 6 | 6 | 0 | 0 | 0 | 100.0 % |
| `lmap.test` | Control flow and procs | 66 | 66 | 0 | 0 | 0 | 100.0 % |
| `load.test` | Packages and loading | 8 | 8 | 0 | 0 | 0 | 100.0 % |
| `lrange.test` | Lists and dicts | 32 | 32 | 0 | 0 | 0 | 100.0 % |
| `lrepeat.test` | Lists and dicts | 12 | 12 | 0 | 0 | 0 | 100.0 % |
| `lreplace.test` | Lists and dicts | 1,787 | 1,787 | 0 | 0 | 0 | 100.0 % |
| `lsearch.test` | Lists and dicts | 118 | 118 | 0 | 0 | 0 | 100.0 % |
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
| `switch.test` | Control flow and procs | 113 | 113 | 0 | 0 | 0 | 100.0 % |
| `thread.test` | Events, timers, and threads | 18 | 18 | 0 | 0 | 0 | 100.0 % |
| `timer.test` | Events, timers, and threads | 54 | 54 | 0 | 0 | 0 | 100.0 % |
| `tm.test` | Packages and loading | 21 | 21 | 0 | 0 | 0 | 100.0 % |
| `unixFCmd.test` | Files and paths | 29 | 29 | 0 | 0 | 0 | 100.0 % |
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

## Tcl 9.1.0

ztcl runs the test suite of Tcl 9.1.0 with `--tcl 9.1`: 176 files with 61,912 tests. The results and the rule of the pass rate are the same as for Tcl 8.6.16. 24,365 of the tests do not apply to ztcl. Of the 37,547 tests that apply, 35,354 pass (94.2 %) and 2,193 are open. [suite9-tests.tsv](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite9-tests.tsv) has one line for each test.

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 61,912 | 100 % |
| Tests that apply | 37,547 | 60.6 % |
| Pass | 35,354 | 57.1 % |
| Open | 2,193 | 3.5 % |
| Do not apply | 24,365 | 39.4 % |

The table has the files of Tcl 9.1.0 with an open test, with the lowest pass rate first.

| File | Apply | Pass | Bug | Missing feature | Message differs | Not triaged | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| `bigdata.test` | 113 | 0 | 0 | 0 | 0 | 113 | 0.0 % |
| `idna.test` | 101 | 0 | 85 | 0 | 16 | 0 | 0.0 % |
| `httpcookie.test` | 60 | 0 | 0 | 60 | 0 | 0 | 0.0 % |
| `ooProp.test` | 59 | 0 | 34 | 0 | 25 | 0 | 0.0 % |
| `icu.test` | 58 | 0 | 0 | 0 | 0 | 58 | 0.0 % |
| `abstractlist.test` | 54 | 0 | 0 | 0 | 0 | 54 | 0.0 % |
| `thread.test` | 52 | 0 | 0 | 0 | 0 | 52 | 0.0 % |
| `httpProxy.test` | 50 | 0 | 0 | 50 | 0 | 0 | 0.0 % |
| `http11.test` | 47 | 0 | 0 | 47 | 0 | 0 | 0.0 % |
| `opt.test` | 30 | 0 | 0 | 30 | 0 | 0 | 0.0 % |
| `source.test` | 23 | 0 | 0 | 0 | 0 | 23 | 0.0 % |
| `iogt.test` | 17 | 0 | 0 | 0 | 0 | 17 | 0.0 % |
| `process.test` | 17 | 0 | 15 | 0 | 2 | 0 | 0.0 % |
| `fileSystemEncoding.test` | 1 | 0 | 0 | 0 | 0 | 1 | 0.0 % |
| `http.test` | 73 | 2 | 0 | 71 | 0 | 0 | 2.7 % |
| `zipfs.test` | 38 | 2 | 9 | 0 | 6 | 21 | 5.3 % |
| `unload.test` | 27 | 2 | 0 | 0 | 5 | 20 | 7.4 % |
| `load.test` | 25 | 2 | 0 | 0 | 6 | 17 | 8.0 % |
| `safe-stock.test` | 10 | 1 | 0 | 9 | 0 | 0 | 10.0 % |
| `ooUtil.test` | 33 | 4 | 24 | 0 | 5 | 0 | 12.1 % |
| `tcltest.test` | 130 | 17 | 0 | 113 | 0 | 0 | 13.1 % |
| `safe.test` | 153 | 51 | 0 | 102 | 0 | 0 | 33.3 % |
| `socket.test` | 23 | 8 | 3 | 0 | 1 | 11 | 34.8 % |
| `timer.test` | 136 | 53 | 50 | 0 | 33 | 0 | 39.0 % |
| `platform.test` | 7 | 3 | 3 | 0 | 0 | 1 | 42.9 % |
| `main.test` | 67 | 31 | 0 | 0 | 0 | 36 | 46.3 % |
| `misc.test` | 2 | 1 | 1 | 0 | 0 | 0 | 50.0 % |
| `zlib.test` | 72 | 48 | 22 | 0 | 2 | 0 | 66.7 % |
| `unixInit.test` | 6 | 4 | 1 | 0 | 0 | 1 | 66.7 % |
| `stack.test` | 3 | 2 | 1 | 0 | 0 | 0 | 66.7 % |
| `exec.test` | 123 | 84 | 4 | 0 | 0 | 35 | 68.3 % |
| `oo.test` | 372 | 265 | 79 | 1 | 27 | 0 | 71.2 % |
| `unixFCmd.test` | 29 | 22 | 6 | 0 | 1 | 0 | 75.9 % |
| `proc.test` | 38 | 29 | 0 | 0 | 0 | 9 | 76.3 % |
| `lseq.test` | 135 | 108 | 22 | 0 | 0 | 5 | 80.0 % |
| `pid.test` | 5 | 4 | 1 | 0 | 0 | 0 | 80.0 % |
| `msgcat.test` | 135 | 109 | 0 | 26 | 0 | 0 | 80.7 % |
| `fCmd.test` | 228 | 187 | 17 | 0 | 9 | 15 | 82.0 % |
| `uplevel.test` | 57 | 47 | 5 | 0 | 5 | 0 | 82.5 % |
| `ioCmd.test` | 274 | 226 | 31 | 0 | 4 | 13 | 82.5 % |
| `get.test` | 6 | 5 | 1 | 0 | 0 | 0 | 83.3 % |
| `utfext.test` | 2,406 | 2,010 | 0 | 0 | 0 | 396 | 83.5 % |
| `event.test` | 36 | 32 | 4 | 0 | 0 | 0 | 88.9 % |
| `interp.test` | 359 | 320 | 26 | 0 | 13 | 0 | 89.1 % |
| `lpop.test` | 38 | 34 | 0 | 0 | 0 | 4 | 89.5 % |
| `appendComp.test` | 48 | 43 | 0 | 0 | 0 | 5 | 89.6 % |
| `autoMkindex.test` | 10 | 9 | 0 | 1 | 0 | 0 | 90.0 % |
| `tm.test` | 21 | 19 | 0 | 0 | 0 | 2 | 90.5 % |
| `rename.test` | 11 | 10 | 1 | 0 | 0 | 0 | 90.9 % |
| `info.test` | 285 | 260 | 24 | 0 | 1 | 0 | 91.2 % |
| `upvar.test` | 62 | 57 | 5 | 0 | 0 | 0 | 91.9 % |
| `pkgMkIndex.test` | 27 | 25 | 0 | 0 | 0 | 2 | 92.6 % |
| `chan.test` | 42 | 39 | 2 | 0 | 0 | 1 | 92.9 % |
| `encoding.test` | 231 | 215 | 9 | 3 | 0 | 4 | 93.1 % |
| `tailcall.test` | 29 | 27 | 0 | 0 | 2 | 0 | 93.1 % |
| `append.test` | 52 | 49 | 3 | 0 | 0 | 0 | 94.2 % |
| `execute.test` | 80 | 76 | 4 | 0 | 0 | 0 | 95.0 % |
| `cmdMZ.test` | 96 | 92 | 2 | 0 | 0 | 2 | 95.8 % |
| `parse.test` | 122 | 117 | 5 | 0 | 0 | 0 | 95.9 % |
| `var.test` | 200 | 192 | 6 | 0 | 2 | 0 | 96.0 % |
| `cmdIL.test` | 162 | 156 | 4 | 0 | 1 | 1 | 96.3 % |
| `env.test` | 27 | 26 | 0 | 0 | 0 | 1 | 96.3 % |
| `history.test` | 62 | 60 | 2 | 0 | 0 | 0 | 96.8 % |
| `init.test` | 37 | 36 | 1 | 0 | 0 | 0 | 97.3 % |
| `fileName.test` | 116 | 113 | 3 | 0 | 0 | 0 | 97.4 % |
| `coroutine.test` | 79 | 77 | 2 | 0 | 0 | 0 | 97.5 % |
| `foreach.test` | 43 | 42 | 1 | 0 | 0 | 0 | 97.7 % |
| `utf.test` | 389 | 381 | 8 | 0 | 0 | 0 | 97.9 % |
| `trace.test` | 273 | 268 | 4 | 0 | 1 | 0 | 98.2 % |
| `string.test` | 1,411 | 1,388 | 23 | 0 | 0 | 0 | 98.4 % |
| `parseExpr.test` | 67 | 66 | 0 | 0 | 1 | 0 | 98.5 % |
| `ioTrans.test` | 69 | 68 | 1 | 0 | 0 | 0 | 98.6 % |
| `set-old.test` | 153 | 151 | 2 | 0 | 0 | 0 | 98.7 % |
| `namespace.test` | 310 | 306 | 4 | 0 | 0 | 0 | 98.7 % |
| `compile.test` | 98 | 97 | 1 | 0 | 0 | 0 | 99.0 % |
| `mathfunc.test` | 98 | 97 | 1 | 0 | 0 | 0 | 99.0 % |
| `error.test` | 318 | 315 | 3 | 0 | 0 | 0 | 99.1 % |
| `basic.test` | 116 | 115 | 1 | 0 | 0 | 0 | 99.1 % |
| `expr-old.test` | 448 | 445 | 3 | 0 | 0 | 0 | 99.3 % |
| `parseOld.test` | 158 | 157 | 1 | 0 | 0 | 0 | 99.4 % |
| `util.test` | 321 | 319 | 2 | 0 | 0 | 0 | 99.4 % |
| `reg.test` | 1,023 | 1,017 | 6 | 0 | 0 | 0 | 99.4 % |
| `binary.test` | 666 | 663 | 2 | 0 | 0 | 1 | 99.5 % |
| `regexp.test` | 253 | 252 | 1 | 0 | 0 | 0 | 99.6 % |
| `format.test` | 267 | 266 | 1 | 0 | 0 | 0 | 99.6 % |
| `mathop.test` | 385 | 384 | 1 | 0 | 0 | 0 | 99.7 % |
| `lrange.test` | 1,764 | 1,760 | 4 | 0 | 0 | 0 | 99.8 % |
| `expr.test` | 2,152 | 2,149 | 3 | 0 | 0 | 0 | 99.9 % |
| `cmdAH.test` | 12,819 | 12,818 | 1 | 0 | 0 | 0 | 100.0 % |

## Each test

[The suite results](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite.md) list each test that does not pass, with its result and the rule of its bucket. [suite-tests.tsv](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite-tests.tsv) has one line for each test.

The [issues with the label `area: Compatibility`](https://github.com/beetlebugorg/ztcl/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22area%3A%20Compatibility%22) track the work on the open tests.

## Run the suite

The repository has no copy of the tests. `./dev suite run` fetches the Tcl source at the tag `core-8-6-16`. Build the suite runner, then run all files:

```sh
zig build -Doptimize=ReleaseSafe suite-runner
./dev suite run -all -j 0
```

The tag `core-9-1-0` runs the suite of Tcl 9.1.0. Its suite runner has the C API at 9.1:

```sh
zig build -Dcext=true -Dtcl-api=9.1 -Doptimize=ReleaseSafe --prefix zig-out/suite-9.1 suite-runner
./dev suite run -tag core-9-1-0 -all -j 0
```

To make this page again, run `./dev suite pages -run`. It runs both suites with and without the JIT, and then writes this page and the pages of the suite results.
