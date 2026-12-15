# Compatibility

ztcl runs the test suite of Tcl 8.6.16: 152 files with 47,133 tests. The run is from 2026-12-15, at commit `49c595c5`. 6,634 of the tests do not apply to ztcl. Of the 40,499 tests that apply, 40,243 pass (99.4 %) and 256 are open.

ztcl also runs the test suite of Tcl 9.1.0: 176 files with 69,285 tests. Of the 48,309 tests that apply, 47,582 pass (98.5 %). [Tcl 9.1.0](#tcl-910) has its totals and its files.

| Suite | Tests | Apply | Pass | Pass rate |
|---|--:|--:|--:|--:|
| Tcl 8.6.16 | 47,133 | 40,499 | 40,243 | 99.4 % |
| Tcl 9.1.0 | 69,285 | 48,309 | 47,582 | 98.5 % |

The pass rate is the count of the tests that pass, divided by the count of the tests that apply.

A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.

## Totals

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 47,133 | 100 % |
| Tests that apply | 40,499 | 85.9 % |
| Pass | 40,243 | 85.4 % |
| Open | 256 | 0.5 % |
| Do not apply | 6,634 | 14.1 % |

## What each result means

| Result | Applies | Meaning | Tests |
|---|---|---|--:|
| Pass | Yes | The test passes. | 40,243 |
| Bug | Yes | A bug in ztcl. | 109 |
| Missing feature | Yes | ztcl does not have the command or the option yet. | 138 |
| Message differs | Yes | The error message or the `-errorcode` differs from Tcl. | 9 |
| Tcl internals | No | The test needs a C test command or the memory debugger of the Tcl test binary. | 3,165 |
| Skipped by tclsh too | No | tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`. | 2,251 |
| Other platform | No | The test is for Windows or macOS, or needs a property of the host. | 727 |
| Absent by design | No | The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler. | 491 |

## Open tests by area

Each test file has one area in `tools/suite/suite-areas.tsv`. The table has the areas with the lowest pass rate first.

| Area | Files | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| Packages and loading | 12 | 813 | 695 | 1 | 117 | 0 | 85.5 % |
| Interpreters and safety | 4 | 438 | 400 | 13 | 20 | 5 | 91.3 % |
| Binary and compression | 2 | 710 | 689 | 21 | 0 | 0 | 97.0 % |
| Commands and variables | 22 | 1,651 | 1,625 | 26 | 0 | 0 | 98.4 % |
| Files and paths | 9 | 578 | 569 | 9 | 0 | 0 | 98.4 % |
| Parser and bytecode | 10 | 681 | 672 | 9 | 0 | 0 | 98.7 % |
| Encodings | 2 | 84 | 83 | 1 | 0 | 0 | 98.8 % |
| Events, timers, and threads | 4 | 111 | 110 | 1 | 0 | 0 | 99.1 % |
| Processes and environment | 6 | 155 | 154 | 1 | 0 | 0 | 99.4 % |
| Sockets and HTTP | 5 | 320 | 318 | 0 | 1 | 1 | 99.4 % |
| Control flow and procs | 16 | 705 | 702 | 1 | 0 | 2 | 99.6 % |
| Channels | 6 | 1,190 | 1,185 | 5 | 0 | 0 | 99.6 % |
| Regular expressions | 3 | 1,435 | 1,429 | 6 | 0 | 0 | 99.6 % |
| Lists and dicts | 12 | 2,731 | 2,725 | 6 | 0 | 0 | 99.8 % |
| Strings | 7 | 2,134 | 2,133 | 1 | 0 | 0 | 100.0 % |
| Expressions and math | 6 | 15,270 | 15,263 | 7 | 0 | 0 | 100.0 % |
| C API of Tcl | 12 | 2,192 | 2,191 | 1 | 0 | 0 | 100.0 % |
| Time and clock | 1 | 8,520 | 8,519 | 0 | 0 | 1 | 100.0 % |
| Namespaces and objects | 5 | 781 | 781 | 0 | 0 | 0 | 100.0 % |
| Windows only | 8 | 0 | 0 | 0 | 0 | 0 | - |

## Open tests by file

The table has the files with the lowest pass rate first, so the worst file is at the top. A file with no test that applies has a dash in the column Pass % and comes last.

| File | Area | Apply | Pass | Bug | Missing feature | Message differs | Pass % |
|---|---|--:|--:|--:|--:|--:|--:|
| `fileSystemEncoding.test` | Encodings | 1 | 0 | 1 | 0 | 0 | 0.0 % |
| `safe-stock.test` | Interpreters and safety | 4 | 1 | 0 | 3 | 0 | 25.0 % |
| `tcltest.test` | Packages and loading | 159 | 42 | 0 | 117 | 0 | 26.4 % |
| `misc.test` | Commands and variables | 2 | 1 | 1 | 0 | 0 | 50.0 % |
| `zlib.test` | Binary and compression | 72 | 52 | 20 | 0 | 0 | 72.2 % |
| `safe.test` | Interpreters and safety | 94 | 77 | 0 | 17 | 0 | 81.9 % |
| `rename.test` | Commands and variables | 11 | 10 | 1 | 0 | 0 | 90.9 % |
| `tailcall.test` | Control flow and procs | 29 | 27 | 0 | 0 | 2 | 93.1 % |
| `interp.test` | Interpreters and safety | 339 | 321 | 13 | 0 | 5 | 94.7 % |
| `execute.test` | Parser and bytecode | 77 | 73 | 4 | 0 | 0 | 94.8 % |
| `info.test` | Commands and variables | 263 | 251 | 12 | 0 | 0 | 95.4 % |
| `parse.test` | Parser and bytecode | 119 | 115 | 4 | 0 | 0 | 96.6 % |
| `history.test` | Commands and variables | 62 | 60 | 2 | 0 | 0 | 96.8 % |
| `fCmd.test` | Files and paths | 189 | 183 | 6 | 0 | 0 | 96.8 % |
| `httpold.test` | Sockets and HTTP | 32 | 31 | 0 | 1 | 0 | 96.9 % |
| `event.test` | Events, timers, and threads | 37 | 36 | 1 | 0 | 0 | 97.3 % |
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
| `fileName.test` | Files and paths | 117 | 116 | 1 | 0 | 0 | 99.1 % |
| `expr-old.test` | Expressions and math | 444 | 441 | 3 | 0 | 0 | 99.3 % |
| `error.test` | Commands and variables | 309 | 307 | 2 | 0 | 0 | 99.4 % |
| `parseOld.test` | Parser and bytecode | 155 | 154 | 1 | 0 | 0 | 99.4 % |
| `socket.test` | Sockets and HTTP | 173 | 172 | 0 | 0 | 1 | 99.4 % |
| `reg.test` | Regular expressions | 1,015 | 1,010 | 5 | 0 | 0 | 99.5 % |
| `io.test` | Channels | 444 | 442 | 2 | 0 | 0 | 99.5 % |
| `regexp.test` | Regular expressions | 241 | 240 | 1 | 0 | 0 | 99.6 % |
| `ioCmd.test` | Channels | 246 | 245 | 1 | 0 | 0 | 99.6 % |
| `format.test` | Strings | 257 | 256 | 1 | 0 | 0 | 99.6 % |
| `mathop.test` | Expressions and math | 349 | 348 | 1 | 0 | 0 | 99.7 % |
| `chanio.test` | Channels | 390 | 389 | 1 | 0 | 0 | 99.7 % |
| `package.test` | Packages and loading | 402 | 401 | 1 | 0 | 0 | 99.8 % |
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
| `namespace.test` | Namespaces and objects | 309 | 309 | 0 | 0 | 0 | 100.0 % |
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
| `result.test` | Commands and variables | 4 | 4 | 0 | 0 | 0 | 100.0 % |
| `scan.test` | Strings | 180 | 180 | 0 | 0 | 0 | 100.0 % |
| `security.test` | Interpreters and safety | 1 | 1 | 0 | 0 | 0 | 100.0 % |
| `set.test` | Commands and variables | 63 | 63 | 0 | 0 | 0 | 100.0 % |
| `source.test` | Files and paths | 23 | 23 | 0 | 0 | 0 | 100.0 % |
| `split.test` | Strings | 17 | 17 | 0 | 0 | 0 | 100.0 % |
| `stack.test` | Parser and bytecode | 3 | 3 | 0 | 0 | 0 | 100.0 % |
| `string.test` | Strings | 1,248 | 1,248 | 0 | 0 | 0 | 100.0 % |
| `stringComp.test` | Strings | 278 | 278 | 0 | 0 | 0 | 100.0 % |
| `subst.test` | Parser and bytecode | 62 | 62 | 0 | 0 | 0 | 100.0 % |
| `switch.test` | Control flow and procs | 113 | 113 | 0 | 0 | 0 | 100.0 % |
| `thread.test` | Events, timers, and threads | 18 | 18 | 0 | 0 | 0 | 100.0 % |
| `timer.test` | Events, timers, and threads | 54 | 54 | 0 | 0 | 0 | 100.0 % |
| `tm.test` | Packages and loading | 21 | 21 | 0 | 0 | 0 | 100.0 % |
| `unixFCmd.test` | Files and paths | 29 | 29 | 0 | 0 | 0 | 100.0 % |
| `unixInit.test` | Processes and environment | 6 | 6 | 0 | 0 | 0 | 100.0 % |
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

ztcl runs the test suite of Tcl 9.1.0 with `--tcl 9.1`: 176 files with 69,285 tests. The results and the rule of the pass rate are the same as for Tcl 8.6.16. 20,976 of the tests do not apply to ztcl. Of the 48,309 tests that apply, 47,582 pass (98.5 %) and 727 are open. [suite9-tests.tsv](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite9-tests.tsv) has one line for each test.

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 69,285 | 100 % |
| Tests that apply | 48,309 | 69.7 % |
| Pass | 47,582 | 68.7 % |
| Open | 727 | 1.0 % |
| Do not apply | 20,976 | 30.3 % |

The table has the files of Tcl 9.1.0 with an open test, with the lowest pass rate first.

| File | Apply | Pass | Bug | Missing feature | Message differs | Not triaged | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|
| `httpProxy.test` | 150 | 0 | 0 | 150 | 0 | 0 | 0.0 % |
| `httpcookie.test` | 60 | 0 | 0 | 60 | 0 | 0 | 0.0 % |
| `icu.test` | 58 | 0 | 0 | 58 | 0 | 0 | 0.0 % |
| `unicodeProperties.test` | 14 | 0 | 0 | 14 | 0 | 0 | 0.0 % |
| `grapheme.test` | 3 | 0 | 0 | 0 | 3 | 0 | 0.0 % |
| `fileSystemEncoding.test` | 1 | 0 | 1 | 0 | 0 | 0 | 0.0 % |
| `safe-stock.test` | 10 | 1 | 0 | 9 | 0 | 0 | 10.0 % |
| `autoMkindex.test` | 10 | 5 | 5 | 0 | 0 | 0 | 50.0 % |
| `platform.test` | 7 | 4 | 3 | 0 | 0 | 0 | 57.1 % |
| `safe.test` | 147 | 103 | 0 | 44 | 0 | 0 | 70.1 % |
| `zlib.test` | 72 | 56 | 16 | 0 | 0 | 0 | 77.8 % |
| `fileSystem.test` | 97 | 80 | 17 | 0 | 0 | 0 | 82.5 % |
| `get.test` | 6 | 5 | 1 | 0 | 0 | 0 | 83.3 % |
| `lseq.test` | 130 | 109 | 21 | 0 | 0 | 0 | 83.8 % |
| `tcltest.test` | 149 | 125 | 0 | 24 | 0 | 0 | 83.9 % |
| `event.test` | 41 | 35 | 6 | 0 | 0 | 0 | 85.4 % |
| `tm.test` | 21 | 19 | 0 | 0 | 0 | 2 | 90.5 % |
| `fCmd.test` | 213 | 193 | 17 | 0 | 3 | 0 | 90.6 % |
| `rename.test` | 11 | 10 | 1 | 0 | 0 | 0 | 90.9 % |
| `http11.test` | 141 | 129 | 0 | 12 | 0 | 0 | 91.5 % |
| `tailcall.test` | 29 | 27 | 0 | 0 | 2 | 0 | 93.1 % |
| `ooProp.test` | 59 | 55 | 4 | 0 | 0 | 0 | 93.2 % |
| `encoding.test` | 225 | 210 | 11 | 3 | 1 | 0 | 93.3 % |
| `zipfs.test` | 490 | 461 | 28 | 0 | 1 | 0 | 94.1 % |
| `append.test` | 52 | 49 | 3 | 0 | 0 | 0 | 94.2 % |
| `info.test` | 285 | 269 | 16 | 0 | 0 | 0 | 94.4 % |
| `execute.test` | 80 | 76 | 4 | 0 | 0 | 0 | 95.0 % |
| `parse.test` | 124 | 118 | 6 | 0 | 0 | 0 | 95.2 % |
| `exec.test` | 97 | 93 | 2 | 0 | 2 | 0 | 95.9 % |
| `interp.test` | 365 | 352 | 12 | 0 | 1 | 0 | 96.4 % |
| `history.test` | 62 | 60 | 2 | 0 | 0 | 0 | 96.8 % |
| `io.test` | 481 | 466 | 15 | 0 | 0 | 0 | 96.9 % |
| `coroutine.test` | 79 | 77 | 2 | 0 | 0 | 0 | 97.5 % |
| `cmdIL.test` | 161 | 157 | 3 | 0 | 1 | 0 | 97.5 % |
| `foreach.test` | 43 | 42 | 1 | 0 | 0 | 0 | 97.7 % |
| `msgcat.test` | 135 | 132 | 0 | 3 | 0 | 0 | 97.8 % |
| `utf.test` | 389 | 381 | 8 | 0 | 0 | 0 | 97.9 % |
| `package.test` | 395 | 388 | 5 | 0 | 2 | 0 | 98.2 % |
| `uplevel.test` | 57 | 56 | 1 | 0 | 0 | 0 | 98.2 % |
| `fileName.test` | 116 | 114 | 2 | 0 | 0 | 0 | 98.3 % |
| `string.test` | 1,411 | 1,389 | 22 | 0 | 0 | 0 | 98.4 % |
| `parseExpr.test` | 67 | 66 | 0 | 0 | 1 | 0 | 98.5 % |
| `trace.test` | 273 | 269 | 4 | 0 | 0 | 0 | 98.5 % |
| `ioTrans.test` | 69 | 68 | 1 | 0 | 0 | 0 | 98.6 % |
| `http.test` | 219 | 216 | 0 | 3 | 0 | 0 | 98.6 % |
| `set-old.test` | 153 | 151 | 2 | 0 | 0 | 0 | 98.7 % |
| `mathfunc.test` | 98 | 97 | 1 | 0 | 0 | 0 | 99.0 % |
| `namespace.test` | 310 | 307 | 3 | 0 | 0 | 0 | 99.0 % |
| `basic.test` | 116 | 115 | 1 | 0 | 0 | 0 | 99.1 % |
| `chanio.test` | 392 | 389 | 3 | 0 | 0 | 0 | 99.2 % |
| `timer.test` | 136 | 135 | 1 | 0 | 0 | 0 | 99.3 % |
| `ioCmd.test` | 274 | 272 | 2 | 0 | 0 | 0 | 99.3 % |
| `expr-old.test` | 448 | 445 | 3 | 0 | 0 | 0 | 99.3 % |
| `parseOld.test` | 158 | 157 | 1 | 0 | 0 | 0 | 99.4 % |
| `util.test` | 321 | 319 | 2 | 0 | 0 | 0 | 99.4 % |
| `reg.test` | 1,023 | 1,017 | 6 | 0 | 0 | 0 | 99.4 % |
| `oo.test` | 372 | 370 | 2 | 0 | 0 | 0 | 99.5 % |
| `socket.test` | 189 | 188 | 0 | 0 | 1 | 0 | 99.5 % |
| `clock.test` | 8,763 | 8,719 | 23 | 7 | 1 | 13 | 99.5 % |
| `binary.test` | 666 | 663 | 2 | 0 | 1 | 0 | 99.5 % |
| `regexp.test` | 253 | 252 | 1 | 0 | 0 | 0 | 99.6 % |
| `format.test` | 269 | 268 | 1 | 0 | 0 | 0 | 99.6 % |
| `misc.test` | 301 | 300 | 1 | 0 | 0 | 0 | 99.7 % |
| `error.test` | 318 | 317 | 1 | 0 | 0 | 0 | 99.7 % |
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
zig build -Doptimize=ReleaseSafe -Dtcl-api=8.6 suite-runner
./dev suite run -all -j 0
```

The tag `core-9-1-0` runs the suite of Tcl 9.1.0. Its suite runner has the C API at 9.1:

```sh
zig build -Dcext=true -Dtcl-api=9.1 -Doptimize=ReleaseSafe --prefix zig-out/suite-9.1 suite-runner
./dev suite run -tag core-9-1-0 -all -j 0
```

To make this page again, run `./dev suite pages -run`. It runs both suites with and without the JIT, and then writes this page and the pages of the suite results.
