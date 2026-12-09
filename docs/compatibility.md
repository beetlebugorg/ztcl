# Compatibility

ztcl runs the test suite of Tcl 8.6.16: 152 files with 47,064 tests. The run is from 2026-12-09, at commit `d40668a7`. 6,642 of the tests do not apply to ztcl. Of the 40,422 tests that apply, 39,628 pass (98.0 %) and 794 are open.

A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs.

## Totals

| Tests | Count | Share of all tests |
|---|--:|--:|
| All tests | 47,064 | 100 % |
| Tests that apply | 40,422 | 85.9 % |
| Pass | 39,628 | 84.2 % |
| Open | 794 | 1.7 % |
| Do not apply | 6,642 | 14.1 % |

## What each result means

| Result | Applies | Meaning | Tests |
|---|---|---|--:|
| Pass | Yes | The test passes. | 39,628 |
| Bug | Yes | A bug in ztcl. | 443 |
| Missing feature | Yes | ztcl does not have the command or the option yet. | 306 |
| Message differs | Yes | The error message or the `-errorcode` differs from Tcl. | 32 |
| Not triaged | Yes | No rule of `tools/suite/suite-buckets.tsv` matches the test yet. | 13 |
| Tcl internals | No | The test needs a C test command or the memory debugger of the Tcl test binary. | 3,168 |
| Skipped by tclsh too | No | tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`. | 2,250 |
| Other platform | No | The test is for Windows or macOS, or needs a property of the host. | 729 |
| Absent by design | No | The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler. | 495 |

## Open tests by area

Each test file has one area in `tools/suite/suite-areas.tsv`. The table has the areas with the most open tests first.

| Area | Files | Apply | Pass | Bug | Missing feature | Message differs | Not triaged | Pass % |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| Packages and loading | 12 | 813 | 635 | 5 | 165 | 8 | 0 | 78.1 % |
| Interpreters and safety | 4 | 438 | 342 | 49 | 42 | 5 | 0 | 78.1 % |
| Commands and variables | 22 | 1,648 | 1,569 | 70 | 9 | 0 | 0 | 95.2 % |
| Binary and compression | 2 | 710 | 640 | 62 | 0 | 7 | 1 | 90.1 % |
| Sockets and HTTP | 5 | 249 | 188 | 5 | 43 | 1 | 12 | 75.5 % |
| Regular expressions | 3 | 1,435 | 1,378 | 14 | 43 | 0 | 0 | 96.0 % |
| Files and paths | 9 | 580 | 527 | 51 | 0 | 2 | 0 | 90.9 % |
| Channels | 6 | 1,188 | 1,149 | 33 | 4 | 2 | 0 | 96.7 % |
| Processes and environment | 6 | 152 | 119 | 33 | 0 | 0 | 0 | 78.3 % |
| Parser and bytecode | 10 | 681 | 657 | 21 | 0 | 3 | 0 | 96.5 % |
| Expressions and math | 6 | 15,270 | 15,248 | 22 | 0 | 0 | 0 | 99.9 % |
| Control flow and procs | 16 | 705 | 687 | 16 | 0 | 2 | 0 | 97.4 % |
| C API of Tcl | 12 | 2,192 | 2,175 | 17 | 0 | 0 | 0 | 99.2 % |
| Lists and dicts | 12 | 2,731 | 2,715 | 16 | 0 | 0 | 0 | 99.4 % |
| Strings | 7 | 2,134 | 2,124 | 10 | 0 | 0 | 0 | 99.5 % |
| Namespaces and objects | 5 | 781 | 772 | 8 | 0 | 1 | 0 | 98.8 % |
| Time and clock | 1 | 8,520 | 8,511 | 8 | 0 | 1 | 0 | 99.9 % |
| Events, timers, and threads | 4 | 111 | 109 | 2 | 0 | 0 | 0 | 98.2 % |
| Encodings | 2 | 84 | 83 | 1 | 0 | 0 | 0 | 98.8 % |
| Windows only | 8 | 0 | 0 | 0 | 0 | 0 | 0 | - |

## Open tests by file

The table has the files with the most open tests first. A file with no test that applies has a dash in the column Pass %.

| File | Area | Apply | Pass | Bug | Missing feature | Message differs | Not triaged | Pass % |
|---|---|--:|--:|--:|--:|--:|--:|--:|
| `tcltest.test` | Packages and loading | 159 | 2 | 0 | 157 | 0 | 0 | 1.3 % |
| `interp.test` | Interpreters and safety | 339 | 279 | 49 | 6 | 5 | 0 | 82.3 % |
| `zlib.test` | Binary and compression | 72 | 13 | 52 | 0 | 6 | 1 | 18.1 % |
| `reg.test` | Regular expressions | 1,015 | 959 | 13 | 43 | 0 | 0 | 94.5 % |
| `http11.test` | Sockets and HTTP | 42 | 0 | 0 | 42 | 0 | 0 | 0.0 % |
| `safe.test` | Interpreters and safety | 94 | 61 | 0 | 33 | 0 | 0 | 64.9 % |
| `info.test` | Commands and variables | 263 | 234 | 29 | 0 | 0 | 0 | 89.0 % |
| `io.test` | Channels | 443 | 423 | 17 | 2 | 1 | 0 | 95.5 % |
| `trace.test` | Commands and variables | 278 | 258 | 20 | 0 | 0 | 0 | 92.8 % |
| `socket.test` | Sockets and HTTP | 102 | 84 | 5 | 0 | 1 | 12 | 82.4 % |
| `fCmd.test` | Files and paths | 189 | 172 | 17 | 0 | 0 | 0 | 91.0 % |
| `main.test` | Processes and environment | 31 | 14 | 17 | 0 | 0 | 0 | 45.2 % |
| `util.test` | C API of Tcl | 2,147 | 2,130 | 17 | 0 | 0 | 0 | 99.2 % |
| `expr.test` | Expressions and math | 14,151 | 14,136 | 15 | 0 | 0 | 0 | 99.9 % |
| `chanio.test` | Channels | 389 | 375 | 11 | 2 | 1 | 0 | 96.4 % |
| `fileName.test` | Files and paths | 117 | 105 | 12 | 0 | 0 | 0 | 89.7 % |
| `binary.test` | Binary and compression | 638 | 627 | 10 | 0 | 1 | 0 | 98.3 % |
| `env.test` | Processes and environment | 19 | 9 | 10 | 0 | 0 | 0 | 47.4 % |
| `clock.test` | Time and clock | 8,520 | 8,511 | 8 | 0 | 1 | 0 | 99.9 % |
| `cmdAH.test` | Files and paths | 141 | 132 | 9 | 0 | 0 | 0 | 93.6 % |
| `config.test` | Commands and variables | 9 | 0 | 0 | 9 | 0 | 0 | 0.0 % |
| `namespace.test` | Namespaces and objects | 309 | 300 | 8 | 0 | 1 | 0 | 97.1 % |
| `tailcall.test` | Control flow and procs | 29 | 20 | 7 | 0 | 2 | 0 | 69.0 % |
| `basic.test` | Parser and bytecode | 112 | 104 | 5 | 0 | 3 | 0 | 92.9 % |
| `load.test` | Packages and loading | 8 | 0 | 0 | 0 | 8 | 0 | 0.0 % |
| `msgcat.test` | Packages and loading | 109 | 101 | 0 | 8 | 0 | 0 | 92.7 % |
| `unixFCmd.test` | Files and paths | 29 | 21 | 6 | 0 | 2 | 0 | 72.4 % |
| `dict.test` | Lists and dicts | 340 | 333 | 7 | 0 | 0 | 0 | 97.9 % |
| `fileSystem.test` | Files and paths | 78 | 71 | 7 | 0 | 0 | 0 | 91.0 % |
| `utf.test` | Strings | 144 | 137 | 7 | 0 | 0 | 0 | 95.1 % |
| `var.test` | Commands and variables | 90 | 83 | 7 | 0 | 0 | 0 | 92.2 % |
| `expr-old.test` | Expressions and math | 444 | 438 | 6 | 0 | 0 | 0 | 98.6 % |
| `proc-old.test` | Control flow and procs | 74 | 68 | 6 | 0 | 0 | 0 | 91.9 % |
| `parse.test` | Parser and bytecode | 119 | 114 | 5 | 0 | 0 | 0 | 95.8 % |
| `execute.test` | Parser and bytecode | 77 | 73 | 4 | 0 | 0 | 0 | 94.8 % |
| `ioCmd.test` | Channels | 246 | 242 | 4 | 0 | 0 | 0 | 98.4 % |
| `cmdIL.test` | Lists and dicts | 140 | 137 | 3 | 0 | 0 | 0 | 97.9 % |
| `error.test` | Commands and variables | 309 | 306 | 3 | 0 | 0 | 0 | 99.0 % |
| `exec.test` | Processes and environment | 91 | 88 | 3 | 0 | 0 | 0 | 96.7 % |
| `init.test` | Packages and loading | 36 | 33 | 3 | 0 | 0 | 0 | 91.7 % |
| `safe-stock.test` | Interpreters and safety | 4 | 1 | 0 | 3 | 0 | 0 | 25.0 % |
| `unixInit.test` | Processes and environment | 6 | 3 | 3 | 0 | 0 | 0 | 50.0 % |
| `upvar.test` | Commands and variables | 57 | 54 | 3 | 0 | 0 | 0 | 94.7 % |
| `compile.test` | Parser and bytecode | 98 | 96 | 2 | 0 | 0 | 0 | 98.0 % |
| `event.test` | Events, timers, and threads | 37 | 35 | 2 | 0 | 0 | 0 | 94.6 % |
| `format.test` | Strings | 257 | 255 | 2 | 0 | 0 | 0 | 99.2 % |
| `history.test` | Commands and variables | 62 | 60 | 2 | 0 | 0 | 0 | 96.8 % |
| `lindex.test` | Lists and dicts | 83 | 81 | 2 | 0 | 0 | 0 | 97.6 % |
| `lsearch.test` | Lists and dicts | 118 | 116 | 2 | 0 | 0 | 0 | 98.3 % |
| `package.test` | Packages and loading | 402 | 400 | 2 | 0 | 0 | 0 | 99.5 % |
| `set-old.test` | Commands and variables | 153 | 151 | 2 | 0 | 0 | 0 | 98.7 % |
| `stack.test` | Parser and bytecode | 3 | 1 | 2 | 0 | 0 | 0 | 33.3 % |
| `subst.test` | Parser and bytecode | 62 | 60 | 2 | 0 | 0 | 0 | 96.8 % |
| `switch.test` | Control flow and procs | 113 | 111 | 2 | 0 | 0 | 0 | 98.2 % |
| `append.test` | Commands and variables | 45 | 44 | 1 | 0 | 0 | 0 | 97.8 % |
| `fileSystemEncoding.test` | Encodings | 1 | 0 | 1 | 0 | 0 | 0 | 0.0 % |
| `foreach.test` | Control flow and procs | 43 | 42 | 1 | 0 | 0 | 0 | 97.7 % |
| `httpold.test` | Sockets and HTTP | 32 | 31 | 0 | 1 | 0 | 0 | 96.9 % |
| `ioTrans.test` | Channels | 69 | 68 | 1 | 0 | 0 | 0 | 98.6 % |
| `list.test` | Lists and dicts | 78 | 77 | 1 | 0 | 0 | 0 | 98.7 % |
| `lset.test` | Lists and dicts | 88 | 87 | 1 | 0 | 0 | 0 | 98.9 % |
| `mathop.test` | Expressions and math | 349 | 348 | 1 | 0 | 0 | 0 | 99.7 % |
| `misc.test` | Commands and variables | 2 | 1 | 1 | 0 | 0 | 0 | 50.0 % |
| `parseOld.test` | Parser and bytecode | 155 | 154 | 1 | 0 | 0 | 0 | 99.4 % |
| `regexp.test` | Regular expressions | 241 | 240 | 1 | 0 | 0 | 0 | 99.6 % |
| `rename.test` | Commands and variables | 11 | 10 | 1 | 0 | 0 | 0 | 90.9 % |
| `split.test` | Strings | 17 | 16 | 1 | 0 | 0 | 0 | 94.1 % |
| `uplevel.test` | Commands and variables | 57 | 56 | 1 | 0 | 0 | 0 | 98.2 % |
| `aaa_exit.test` | Control flow and procs | 2 | 2 | 0 | 0 | 0 | 0 | 100.0 % |
| `appendComp.test` | Commands and variables | 43 | 43 | 0 | 0 | 0 | 0 | 100.0 % |
| `apply.test` | Control flow and procs | 38 | 38 | 0 | 0 | 0 | 0 | 100.0 % |
| `assemble.test` | Parser and bytecode | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `assocd.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `async.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `autoMkindex.test` | Packages and loading | 10 | 10 | 0 | 0 | 0 | 0 | 100.0 % |
| `case.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 0 | 100.0 % |
| `chan.test` | Channels | 41 | 41 | 0 | 0 | 0 | 0 | 100.0 % |
| `cmdInfo.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `cmdMZ.test` | Commands and variables | 91 | 91 | 0 | 0 | 0 | 0 | 100.0 % |
| `compExpr-old.test` | Expressions and math | 183 | 183 | 0 | 0 | 0 | 0 | 100.0 % |
| `compExpr.test` | Expressions and math | 76 | 76 | 0 | 0 | 0 | 0 | 100.0 % |
| `concat.test` | Commands and variables | 9 | 9 | 0 | 0 | 0 | 0 | 100.0 % |
| `coroutine.test` | Control flow and procs | 56 | 56 | 0 | 0 | 0 | 0 | 100.0 % |
| `dcall.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `dstring.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `encoding.test` | Encodings | 83 | 83 | 0 | 0 | 0 | 0 | 100.0 % |
| `eval.test` | Commands and variables | 12 | 12 | 0 | 0 | 0 | 0 | 100.0 % |
| `for-old.test` | Control flow and procs | 9 | 9 | 0 | 0 | 0 | 0 | 100.0 % |
| `for.test` | Control flow and procs | 64 | 64 | 0 | 0 | 0 | 0 | 100.0 % |
| `get.test` | Commands and variables | 6 | 6 | 0 | 0 | 0 | 0 | 100.0 % |
| `http.test` | Sockets and HTTP | 73 | 73 | 0 | 0 | 0 | 0 | 100.0 % |
| `httpPipeline.test` | Sockets and HTTP | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `if-old.test` | Control flow and procs | 33 | 33 | 0 | 0 | 0 | 0 | 100.0 % |
| `if.test` | Control flow and procs | 73 | 73 | 0 | 0 | 0 | 0 | 100.0 % |
| `incr-old.test` | Commands and variables | 14 | 14 | 0 | 0 | 0 | 0 | 100.0 % |
| `incr.test` | Commands and variables | 66 | 66 | 0 | 0 | 0 | 0 | 100.0 % |
| `indexObj.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `iogt.test` | Channels | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `join.test` | Strings | 10 | 10 | 0 | 0 | 0 | 0 | 100.0 % |
| `link.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `linsert.test` | Lists and dicts | 28 | 28 | 0 | 0 | 0 | 0 | 100.0 % |
| `listObj.test` | C API of Tcl | 42 | 42 | 0 | 0 | 0 | 0 | 100.0 % |
| `llength.test` | Lists and dicts | 6 | 6 | 0 | 0 | 0 | 0 | 100.0 % |
| `lmap.test` | Control flow and procs | 66 | 66 | 0 | 0 | 0 | 0 | 100.0 % |
| `lrange.test` | Lists and dicts | 32 | 32 | 0 | 0 | 0 | 0 | 100.0 % |
| `lrepeat.test` | Lists and dicts | 12 | 12 | 0 | 0 | 0 | 0 | 100.0 % |
| `lreplace.test` | Lists and dicts | 1,787 | 1,787 | 0 | 0 | 0 | 0 | 100.0 % |
| `lsetComp.test` | Lists and dicts | 19 | 19 | 0 | 0 | 0 | 0 | 100.0 % |
| `macOSXFCmd.test` | Files and paths | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `macOSXLoad.test` | Packages and loading | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `namespace-old.test` | Namespaces and objects | 126 | 126 | 0 | 0 | 0 | 0 | 100.0 % |
| `notify.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `nre.test` | Parser and bytecode | 5 | 5 | 0 | 0 | 0 | 0 | 100.0 % |
| `obj.test` | C API of Tcl | 3 | 3 | 0 | 0 | 0 | 0 | 100.0 % |
| `oo.test` | Namespaces and objects | 289 | 289 | 0 | 0 | 0 | 0 | 100.0 % |
| `ooNext2.test` | Namespaces and objects | 57 | 57 | 0 | 0 | 0 | 0 | 100.0 % |
| `opt.test` | Packages and loading | 31 | 31 | 0 | 0 | 0 | 0 | 100.0 % |
| `parseExpr.test` | Expressions and math | 67 | 67 | 0 | 0 | 0 | 0 | 100.0 % |
| `pid.test` | Processes and environment | 5 | 5 | 0 | 0 | 0 | 0 | 100.0 % |
| `pkgMkIndex.test` | Packages and loading | 25 | 25 | 0 | 0 | 0 | 0 | 100.0 % |
| `platform.test` | Packages and loading | 5 | 5 | 0 | 0 | 0 | 0 | 100.0 % |
| `proc.test` | Control flow and procs | 29 | 29 | 0 | 0 | 0 | 0 | 100.0 % |
| `pwd.test` | Files and paths | 3 | 3 | 0 | 0 | 0 | 0 | 100.0 % |
| `regexpComp.test` | Regular expressions | 179 | 179 | 0 | 0 | 0 | 0 | 100.0 % |
| `registry.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `resolver.test` | Namespaces and objects | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `result.test` | Commands and variables | 1 | 1 | 0 | 0 | 0 | 0 | 100.0 % |
| `scan.test` | Strings | 180 | 180 | 0 | 0 | 0 | 0 | 100.0 % |
| `security.test` | Interpreters and safety | 1 | 1 | 0 | 0 | 0 | 0 | 100.0 % |
| `set.test` | Commands and variables | 63 | 63 | 0 | 0 | 0 | 0 | 100.0 % |
| `source.test` | Files and paths | 23 | 23 | 0 | 0 | 0 | 0 | 100.0 % |
| `string.test` | Strings | 1,248 | 1,248 | 0 | 0 | 0 | 0 | 100.0 % |
| `stringComp.test` | Strings | 278 | 278 | 0 | 0 | 0 | 0 | 100.0 % |
| `stringObj.test` | C API of Tcl | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `thread.test` | Events, timers, and threads | 18 | 18 | 0 | 0 | 0 | 0 | 100.0 % |
| `timer.test` | Events, timers, and threads | 54 | 54 | 0 | 0 | 0 | 0 | 100.0 % |
| `tm.test` | Packages and loading | 21 | 21 | 0 | 0 | 0 | 0 | 100.0 % |
| `unixFile.test` | Files and paths | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `unixForkEvent.test` | Processes and environment | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `unixNotfy.test` | Events, timers, and threads | 2 | 2 | 0 | 0 | 0 | 0 | 100.0 % |
| `unknown.test` | Commands and variables | 7 | 7 | 0 | 0 | 0 | 0 | 100.0 % |
| `unload.test` | Packages and loading | 7 | 7 | 0 | 0 | 0 | 0 | 100.0 % |
| `while-old.test` | Control flow and procs | 15 | 15 | 0 | 0 | 0 | 0 | 100.0 % |
| `while.test` | Control flow and procs | 46 | 46 | 0 | 0 | 0 | 0 | 100.0 % |
| `winConsole.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `winDde.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `winFCmd.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `winFile.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `winNotify.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `winPipe.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `winTime.test` | Windows only | 0 | 0 | 0 | 0 | 0 | 0 | - |
| `word.test` | Parser and bytecode | 50 | 50 | 0 | 0 | 0 | 0 | 100.0 % |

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
