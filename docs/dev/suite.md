# Tcl 8.6.16 suite results

`./dev suite pages` makes this page. Do not edit it by hand. Run on 2026-12-16 at commit `0ef9be42`, with the `ztcl` program `zig-out/bin/ztcl --test-commands` (Debug) on all 152 test files. `docs/dev/suite-tests.tsv` has one line for each test.

A test is applicable when it is outside the buckets `design`, `platform`, `internals`, and `tcl`. The goal of issue 244 is a pass for each applicable test.

## Totals

| Run | Total | Pass | Fail | Skip | Unreached |
|---|---|---|---|---|---|
| Interpreter | 47,133 | 41,052 | 537 | 5,426 | 118 |
| JIT (`-j`) | 47,133 | 41,052 | 537 | 5,426 | 118 |

Unreached is the test count of `tools/suite/suite-scope.tsv` minus the tests that ran: the file stopped before them.

## Tcl 9.1.0

`./dev suite pages -run` runs the 176 test files of Tcl 9.1.0 with `--tcl 9.1`, with and without the JIT. `docs/dev/suite9-tests.tsv` has one line for each test, and `docs/dev/suite-counts-9.tsv` has the pass count of each file. The scheduled CI run checks the counts. The counts do not compare with the counts of 8.6.16: the files differ.

| Run | Total | Apply | Pass | Pass rate |
|---|---|---|---|---|
| Interpreter | 69,288 | 48,314 | 47,737 | 98.8 % |
| JIT (`-j`) | 69,288 | 48,314 | 47,736 | 98.8 % |

The pass count of the interpreter comes from the records of the tests, as on the page Compatibility. The pass count of the JIT comes from the summary line of each file. A file that stops before its summary line has no count there.

A test applies when it is outside the buckets `design`, `platform`, `internals`, and `tcl`, as for 8.6.16. The rules of `tools/suite/suite9-buckets.tsv` come before the rules of `tools/suite/suite-buckets.tsv`. `tools/suite/suite9-scope.tsv` has the test count of each file.

The test commands of the C API run in the `ztcl` program of `zig build -Dcext=true`, with `--test-commands`. The stand-ins are in `src/cli/testcmds_capi.zig`.

These commands of the Tcl test binary check the internal forms of values in Tcl, which ztcl does not have. They have no stand-in, by design, and their tests stay skipped. The counts are of the run of all 176 files at commit `1e9c2a38`.

| Command | Skipped tests | What the tests check |
|---|---|---|
| `testobj` | 9,691 | The type, the reference count, and the shimmer of a Tcl_Obj: listTypes.test asserts the abstract list types of Tcl 9 (arithseries, repeatedList, reversedList, and a list with a span). ztcl has one form of a list. |
| `testmsb` | 422 | TclMSB, the most significant bit of an integer, an internal function. |
| `testhashsystemhash` | 299 | A hash table on the system allocator. |
| `testlistrep` | 227 | The store, the span, and the slots of the list form of Tcl 9. |
| `testlistapi` | 163 | The functions of the abstract list types of Tcl 9. |

## Buckets

The tests of the interpreter run that do not pass, by bucket.

| Bucket | Meaning | Tests |
|---|---|---|
| `bug` | A bug in ztcl | 130 |
| `feature` | A missing feature or option | 138 |
| `message` | An error message or -errorcode differs | 8 |
| `internals` | Needs Tcl internals (C test commands, memory debugging) | 2,295 |
| `design` | Absent by design | 491 |
| `platform` | Platform only | 768 |
| `tcl` | Skipped by tclsh too (knownBug, emptyTest, and others) | 2,251 |
| `untriaged` | Not triaged yet | 0 |

Applicable tests: 41,328. Pass rate of the applicable tests: 99.3 %.

## Reasons

The tests of the buckets `bug`, `feature`, `message`, and `untriaged`, by the reason of their rule in `tools/suite/suite-buckets.tsv`.

| Bucket | Reason | Tests |
|---|---|---|
| `bug` | encodings: the result differs | 50 |
| `bug` | the result differs from tclsh 8.6.16 | 41 |
| `bug` | 'interp': the result differs | 8 |
| `bug` | channels: the result differs | 7 |
| `bug` | the setup or the cleanup of the test fails | 7 |
| `bug` | 'expr': the result differs | 6 |
| `bug` | 'info': the result differs | 6 |
| `bug` | file names and 'glob': the result differs | 3 |
| `bug` | 'binary': the result differs | 1 |
| `bug` | regular expressions: the match differs | 1 |
| `feature` | the real 'tcltest' package; the suite runs a stand-in | 117 |
| `feature` | the 'safe' package | 20 |
| `feature` | the 'http' package | 1 |
| `message` | an error where tclsh also gives one, with another message | 8 |

## Internals by test command

The tests of the bucket `internals`, by the command of the Tcl test binary that blocks them (issue 480). The path is from `tools/suite/suite-internals.tsv`: `C package` is Tcl's own test command, built as a C package on the stubs of ztcl; `runner` is a stand-in in `tools/build/suite_cmds.zig`; `design` tests check the internal layout of Tcl. The other commands are in one line, and a test with no command name is in the line of its file.

| Command | Tests | Path | What the tests check |
|---|---|---|---|
| `testchannel` | 861 | C package | The state of the channel layer: buffered bytes, queued output, reference counts, and the cut and splice of a channel between threads. |
| `testsetplatform` | 282 | runner | The file name rules of Windows on Unix: 'file join', 'file split', and 'glob' of another platform. |
| `testobj` | 243 | C package | Tcl_Obj types, reference counts, and shimmering through the C API. |
| `testexprparser` | 217 | C package | The token tree of Tcl_ParseExpr. |
| `testdoubledigits` | 126 | C package | The digit generation of TclDoubleDigits, an internal stub. |
| `testparser` | 117 | C package | The token tree of Tcl_ParseCommand. |
| `Tcltest` | 36 | C package | A test that needs any command of the Tcl test binary. |
| `drainEventQueue` | 34 | C package | The event queue of the main thread, through 'testthread event' of the Tcl test binary. |
| `testnrelevels` | 33 | design | The depth of the native C stack of Tcl's non-recursive engine (NRE). ztcl has no NRE. |
| `testchmod` | 24 | runner | A change of the permission bits of a file, for the setup of a test. |
| `testfilehandler` | 22 | C package | Tcl_CreateFileHandler on pipes. |
| `testmathfunctions` | 21 | C package | Math functions that C code makes with Tcl_CreateMathFunc. |
| `pkgua.soRequired` | 20 | C package | The C test package pkgua for 'load' and 'unload'. |
| `testfevent` | 18 | C package | Events that run in a second interpreter. |
| other, async.test | 3 | C package | Tests of the C API in a file of the bucket. |
| other, link.test | 3 | C package | Tests of the C API in a file of the bucket. |
| other, indexObj.test | 2 | C package | Tests of the C API in a file of the bucket. |
| other, cmdInfo.test | 1 | C package | Tests of the C API in a file of the bucket. |
| other, utf.test | 1 | C package | Tests of the C API in a file of the bucket. |
| 40 other commands | 230 | C package | Other functions of the C API, one command for each. |

## JIT differences

Each test has the same result in the two runs.

## Files

| File | Scope | Total | Pass | Fail | Skip | Unreached | JIT pass | JIT fail | JIT skip |
|---|---|---|---|---|---|---|---|---|---|
| aaa_exit.test | decide | 2 | 2 | 0 | 0 | 0 | 2 | 0 | 0 |
| append.test | in | 45 | 44 | 1 | 0 | 0 | 44 | 1 | 0 |
| appendComp.test | in | 48 | 43 | 0 | 5 | 0 | 43 | 0 | 5 |
| apply.test | in | 42 | 38 | 0 | 4 | 0 | 38 | 0 | 4 |
| assemble.test | na | 284 | 0 | 280 | 4 | 0 | 0 | 280 | 4 |
| assocd.test | na | 11 | 11 | 0 | 0 | 0 | 11 | 0 | 0 |
| async.test | na | 12 | 9 | 3 | 0 | 0 | 9 | 3 | 0 |
| autoMkindex.test | decide | 11 | 10 | 0 | 1 | 0 | 10 | 0 | 1 |
| basic.test | in | 146 | 115 | 0 | 31 | 0 | 115 | 0 | 31 |
| binary.test | in | 717 | 637 | 1 | 79 | 0 | 637 | 1 | 79 |
| case.test | in | 15 | 15 | 0 | 0 | 0 | 15 | 0 | 0 |
| chan.test | decide | 41 | 41 | 0 | 0 | 0 | 41 | 0 | 0 |
| chanio.test | decide | 777 | 389 | 2 | 386 | 0 | 389 | 2 | 386 |
| clock.test | decide | 8,532 | 8,523 | 1 | 7 | 1 | 8,523 | 1 | 7 |
| cmdAH.test | decide | 323 | 139 | 2 | 182 | 0 | 139 | 2 | 182 |
| cmdIL.test | in | 146 | 139 | 1 | 6 | 0 | 139 | 1 | 6 |
| cmdInfo.test | na | 12 | 11 | 1 | 0 | 0 | 11 | 1 | 0 |
| cmdMZ.test | in | 92 | 91 | 0 | 1 | 0 | 91 | 0 | 1 |
| compExpr-old.test | in | 190 | 183 | 0 | 7 | 0 | 183 | 0 | 7 |
| compExpr.test | in | 80 | 76 | 0 | 4 | 0 | 76 | 0 | 4 |
| compile.test | in | 171 | 98 | 62 | 11 | 0 | 98 | 62 | 11 |
| concat.test | in | 9 | 9 | 0 | 0 | 0 | 9 | 0 | 0 |
| config.test | decide | 9 | 9 | 0 | 0 | 0 | 9 | 0 | 0 |
| coroutine.test | in | 59 | 56 | 0 | 3 | 0 | 56 | 0 | 3 |
| dcall.test | na | 6 | 6 | 0 | 0 | 0 | 6 | 0 | 0 |
| dict.test | in | 342 | 340 | 0 | 2 | 0 | 340 | 0 | 2 |
| dstring.test | na | 44 | 44 | 0 | 0 | 0 | 44 | 0 | 0 |
| encoding.test | decide | 101 | 92 | 4 | 5 | 0 | 92 | 4 | 5 |
| env.test | decide | 26 | 22 | 0 | 4 | 0 | 22 | 0 | 4 |
| error.test | in | 317 | 307 | 2 | 8 | 0 | 307 | 2 | 8 |
| eval.test | in | 12 | 12 | 0 | 0 | 0 | 12 | 0 | 0 |
| event.test | decide | 66 | 37 | 5 | 24 | 0 | 37 | 5 | 24 |
| exec.test | decide | 100 | 90 | 1 | 9 | 0 | 90 | 1 | 9 |
| execute.test | in | 157 | 73 | 4 | 80 | 0 | 73 | 4 | 80 |
| expr-old.test | in | 460 | 441 | 3 | 16 | 0 | 441 | 3 | 16 |
| expr.test | in | 14,185 | 14,148 | 3 | 34 | 0 | 14,148 | 3 | 34 |
| fCmd.test | decide | 256 | 183 | 25 | 48 | 0 | 183 | 25 | 48 |
| fileName.test | decide | 300 | 116 | 6 | 178 | 0 | 116 | 6 | 178 |
| fileSystem.test | decide | 137 | 76 | 2 | 59 | 0 | 76 | 2 | 59 |
| fileSystemEncoding.test | decide | 1 | 0 | 1 | 0 | 0 | 0 | 1 | 0 |
| for-old.test | in | 9 | 9 | 0 | 0 | 0 | 9 | 0 | 0 |
| for.test | in | 88 | 64 | 0 | 24 | 0 | 64 | 0 | 24 |
| foreach.test | in | 43 | 42 | 1 | 0 | 0 | 42 | 1 | 0 |
| format.test | in | 266 | 256 | 1 | 9 | 0 | 256 | 1 | 9 |
| get.test | in | 22 | 6 | 0 | 16 | 0 | 6 | 0 | 16 |
| history.test | decide | 62 | 60 | 2 | 0 | 0 | 60 | 2 | 0 |
| http.test | decide | 75 | 73 | 0 | 2 | 0 | 73 | 0 | 2 |
| http11.test | decide | 43 | 42 | 0 | 1 | 0 | 42 | 0 | 1 |
| httpPipeline.test | decide | 1,996 | 0 | 0 | 1,996 | 0 | 0 | 0 | 1,996 |
| httpold.test | decide | 32 | 31 | 0 | 0 | 1 | 31 | 0 | 0 |
| if-old.test | in | 33 | 33 | 0 | 0 | 0 | 33 | 0 | 0 |
| if.test | in | 73 | 73 | 0 | 0 | 0 | 73 | 0 | 0 |
| incr-old.test | in | 14 | 14 | 0 | 0 | 0 | 14 | 0 | 0 |
| incr.test | in | 66 | 66 | 0 | 0 | 0 | 66 | 0 | 0 |
| indexObj.test | na | 45 | 43 | 2 | 0 | 0 | 43 | 2 | 0 |
| info.test | in | 266 | 257 | 6 | 3 | 0 | 257 | 6 | 3 |
| init.test | decide | 36 | 36 | 0 | 0 | 0 | 36 | 0 | 0 |
| interp.test | decide | 352 | 333 | 12 | 7 | 0 | 333 | 12 | 7 |
| io.test | decide | 830 | 442 | 3 | 385 | 0 | 442 | 3 | 385 |
| ioCmd.test | decide | 348 | 245 | 1 | 102 | 0 | 245 | 1 | 102 |
| ioTrans.test | decide | 106 | 68 | 1 | 37 | 0 | 68 | 1 | 37 |
| iogt.test | decide | 17 | 0 | 0 | 17 | 0 | 0 | 0 | 17 |
| join.test | in | 10 | 10 | 0 | 0 | 0 | 10 | 0 | 0 |
| lindex.test | in | 83 | 81 | 2 | 0 | 0 | 81 | 2 | 0 |
| link.test | na | 29 | 26 | 3 | 0 | 0 | 26 | 3 | 0 |
| linsert.test | in | 28 | 28 | 0 | 0 | 0 | 28 | 0 | 0 |
| list.test | in | 78 | 78 | 0 | 0 | 0 | 78 | 0 | 0 |
| listObj.test | in | 47 | 42 | 0 | 5 | 0 | 42 | 0 | 5 |
| llength.test | in | 6 | 6 | 0 | 0 | 0 | 6 | 0 | 0 |
| lmap.test | in | 66 | 66 | 0 | 0 | 0 | 66 | 0 | 0 |
| load.test | decide | 30 | 8 | 0 | 22 | 0 | 8 | 0 | 22 |
| lrange.test | in | 34 | 32 | 0 | 2 | 0 | 32 | 0 | 2 |
| lrepeat.test | in | 12 | 12 | 0 | 0 | 0 | 12 | 0 | 0 |
| lreplace.test | in | 1,787 | 1,787 | 0 | 0 | 0 | 1,787 | 0 | 0 |
| lsearch.test | in | 118 | 118 | 0 | 0 | 0 | 118 | 0 | 0 |
| lset.test | in | 89 | 87 | 1 | 1 | 0 | 87 | 1 | 1 |
| lsetComp.test | in | 19 | 19 | 0 | 0 | 0 | 19 | 0 | 0 |
| macOSXFCmd.test | na | 14 | 0 | 0 | 14 | 0 | 0 | 0 | 14 |
| macOSXLoad.test | na | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| main.test | decide | 67 | 31 | 0 | 36 | 0 | 31 | 0 | 36 |
| mathop.test | in | 349 | 348 | 1 | 0 | 0 | 348 | 1 | 0 |
| misc.test | in | 301 | 301 | 0 | 0 | 0 | 301 | 0 | 0 |
| msgcat.test | decide | 109 | 109 | 0 | 0 | 0 | 109 | 0 | 0 |
| namespace-old.test | in | 126 | 126 | 0 | 0 | 0 | 126 | 0 | 0 |
| namespace.test | in | 313 | 309 | 1 | 3 | 0 | 309 | 1 | 3 |
| notify.test | na | 23 | 23 | 0 | 0 | 0 | 23 | 0 | 0 |
| nre.test | in | 28 | 5 | 0 | 23 | 0 | 5 | 0 | 23 |
| obj.test | na | 92 | 3 | 0 | 89 | 0 | 3 | 0 | 89 |
| oo.test | in | 306 | 289 | 0 | 17 | 0 | 289 | 0 | 17 |
| ooNext2.test | in | 62 | 57 | 0 | 5 | 0 | 57 | 0 | 5 |
| opt.test | decide | 31 | 31 | 0 | 0 | 0 | 31 | 0 | 0 |
| package.test | decide | 402 | 401 | 1 | 0 | 0 | 401 | 1 | 0 |
| parse.test | in | 271 | 121 | 3 | 147 | 0 | 121 | 3 | 147 |
| parseExpr.test | in | 284 | 67 | 0 | 217 | 0 | 67 | 0 | 217 |
| parseOld.test | in | 158 | 158 | 0 | 0 | 0 | 158 | 0 | 0 |
| pid.test | decide | 5 | 5 | 0 | 0 | 0 | 5 | 0 | 0 |
| pkgMkIndex.test | decide | 27 | 25 | 0 | 2 | 0 | 25 | 0 | 2 |
| platform.test | decide | 6 | 5 | 0 | 1 | 0 | 5 | 0 | 1 |
| proc-old.test | in | 74 | 74 | 0 | 0 | 0 | 74 | 0 | 0 |
| proc.test | in | 38 | 29 | 0 | 9 | 0 | 29 | 0 | 9 |
| pwd.test | decide | 3 | 3 | 0 | 0 | 0 | 3 | 0 | 0 |
| reg.test | in | 1,141 | 1,030 | 1 | 110 | 0 | 1,030 | 1 | 110 |
| regexp.test | in | 244 | 240 | 1 | 3 | 0 | 240 | 1 | 3 |
| regexpComp.test | in | 179 | 179 | 0 | 0 | 0 | 179 | 0 | 0 |
| registry.test | na | 125 | 0 | 0 | 125 | 0 | 0 | 0 | 125 |
| rename.test | in | 19 | 11 | 0 | 8 | 0 | 11 | 0 | 8 |
| resolver.test | na | 10 | 0 | 0 | 10 | 0 | 0 | 0 | 10 |
| result.test | na | 26 | 4 | 0 | 22 | 0 | 4 | 0 | 22 |
| safe-stock.test | decide | 4 | 1 | 3 | 0 | 0 | 1 | 3 | 0 |
| safe.test | decide | 102 | 77 | 17 | 8 | 0 | 77 | 17 | 8 |
| scan.test | in | 181 | 180 | 0 | 1 | 0 | 180 | 0 | 1 |
| security.test | decide | 1 | 1 | 0 | 0 | 0 | 1 | 0 | 0 |
| set-old.test | in | 153 | 152 | 1 | 0 | 0 | 152 | 1 | 0 |
| set.test | in | 64 | 64 | 0 | 0 | 0 | 64 | 0 | 0 |
| socket.test | decide | 175 | 172 | 1 | 2 | 0 | 172 | 1 | 2 |
| source.test | decide | 23 | 23 | 0 | 0 | 0 | 23 | 0 | 0 |
| split.test | in | 17 | 17 | 0 | 0 | 0 | 17 | 0 | 0 |
| stack.test | decide | 3 | 3 | 0 | 0 | 0 | 3 | 0 | 0 |
| string.test | in | 1,266 | 1,252 | 6 | 8 | 0 | 1,252 | 6 | 8 |
| stringComp.test | in | 279 | 278 | 0 | 1 | 0 | 278 | 0 | 1 |
| stringObj.test | na | 75 | 0 | 0 | 75 | 0 | 0 | 0 | 75 |
| subst.test | in | 63 | 63 | 0 | 0 | 0 | 63 | 0 | 0 |
| switch.test | in | 113 | 113 | 0 | 0 | 0 | 113 | 0 | 0 |
| tailcall.test | in | 37 | 27 | 2 | 8 | 0 | 27 | 2 | 8 |
| tcltest.test | decide | 159 | 42 | 0 | 1 | 116 | 42 | 0 | 1 |
| thread.test | decide | 52 | 18 | 0 | 34 | 0 | 18 | 0 | 34 |
| timer.test | decide | 54 | 54 | 0 | 0 | 0 | 54 | 0 | 0 |
| tm.test | decide | 21 | 21 | 0 | 0 | 0 | 21 | 0 | 0 |
| trace.test | in | 295 | 278 | 0 | 17 | 0 | 278 | 0 | 17 |
| unixFCmd.test | decide | 49 | 29 | 1 | 19 | 0 | 29 | 1 | 19 |
| unixFile.test | decide | 7 | 7 | 0 | 0 | 0 | 7 | 0 | 0 |
| unixForkEvent.test | na | 1 | 0 | 0 | 1 | 0 | 0 | 0 | 1 |
| unixInit.test | decide | 8 | 6 | 0 | 2 | 0 | 6 | 0 | 2 |
| unixNotfy.test | decide | 4 | 2 | 0 | 2 | 0 | 2 | 0 | 2 |
| unknown.test | in | 7 | 7 | 0 | 0 | 0 | 7 | 0 | 0 |
| unload.test | decide | 27 | 7 | 0 | 20 | 0 | 7 | 0 | 20 |
| uplevel.test | in | 57 | 56 | 1 | 0 | 0 | 56 | 1 | 0 |
| upvar.test | in | 65 | 57 | 0 | 8 | 0 | 57 | 0 | 8 |
| utf.test | in | 498 | 368 | 46 | 84 | 0 | 368 | 46 | 84 |
| util.test | in | 2,291 | 2,157 | 1 | 133 | 0 | 2,157 | 1 | 133 |
| var.test | in | 110 | 90 | 0 | 20 | 0 | 90 | 0 | 20 |
| while-old.test | in | 15 | 15 | 0 | 0 | 0 | 15 | 0 | 0 |
| while.test | in | 46 | 46 | 0 | 0 | 0 | 46 | 0 | 0 |
| winConsole.test | na | 1 | 0 | 0 | 1 | 0 | 0 | 0 | 1 |
| winDde.test | na | 50 | 0 | 0 | 50 | 0 | 0 | 0 | 50 |
| winFCmd.test | na | 178 | 0 | 0 | 178 | 0 | 0 | 0 | 178 |
| winFile.test | na | 11 | 0 | 0 | 11 | 0 | 0 | 0 | 11 |
| winNotify.test | na | 14 | 0 | 0 | 14 | 0 | 0 | 0 | 14 |
| winPipe.test | na | 56 | 0 | 0 | 56 | 0 | 0 | 0 | 56 |
| winTime.test | na | 3 | 0 | 0 | 3 | 0 | 0 | 0 | 3 |
| word.test | in | 50 | 50 | 0 | 0 | 0 | 50 | 0 | 0 |
| zlib.test | decide | 73 | 67 | 5 | 1 | 0 | 67 | 5 | 1 |

## Tests that do not pass

Each failure has its own line. Skips are grouped by the constraint that stopped them.

### append.test

| Test | Bucket | Result (start) |
|---|---|---|
| append-9.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {can't read "myvar(key)": no such variable} \| want: 0 {{new value}} |

### appendComp.test

| Skipped by | Tests | Bucket |
|---|---|---|
| expr:bug-3057639 | 5 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |

### apply.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 3 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| applylambda | 1 | `internals`: a C test command or package of the Tcl test binary |

### assemble.test

| Test | Bucket | Result (start) |
|---|---|---|
| assemble-1.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-1.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-1.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {invalid command name "assemble"     wh... |
| assemble-1.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: this is a test |
| assemble-10.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-10.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-10.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 11 |
| assemble-10.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 11 |
| assemble-10.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 11 |
| assemble-10.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-10.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-11.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-11.10 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 123 |
| assemble-11.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-11.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-11.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 0 |
| assemble-11.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 0 0 |
| assemble-11.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: a 1 b 222 c 3 |
| assemble-11.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: a 1 b {2 2} c 3 |
| assemble-11.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 123 |
| assemble-11.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 123 |
| assemble-12.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-12.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-12.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-12.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 8 |
| assemble-12.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 8 |
| assemble-12.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-13.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-13.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-13.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-13.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-13.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-13.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-13.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: -127 0 |
| assemble-13.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 8 |
| assemble-13.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-14.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-14.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-14.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-14.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-14.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-14.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: -127 0 |
| assemble-14.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 8 |
| assemble-15.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-15.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-15.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-15.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: bad index "rubbish"* |
| assemble-15.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: c |
| assemble-15.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: b |
| assemble-15.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: c |
| assemble-15.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want:  |
| assemble-15.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want:  |
| assemble-16.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-16.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-16.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-16.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-16.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::assemble" \| want: 1 2 |
| assemble-16.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 1 1 1 |
| assemble-17.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-17.10 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: x |
| assemble-17.11 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: no yes |
| assemble-17.12 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: yes no |
| assemble-17.13 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-17.14 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: invalid command name "assemble"     while executing "assemble {#1      #2  ... |
| assemble-17.15 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: -abababababababababababababababab- |
| assemble-17.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-17.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-17.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-17.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-17.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-17.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-17.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: ceadbf |
| assemble-17.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: abcd |
| assemble-18.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-18.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-18.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-18.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-18.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-18.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {a b c} {d e f} {g h j} |
| assemble-18.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: d e f |
| assemble-18.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: h |
| assemble-19.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-19.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-19.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-19.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-19.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-19.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want:  |
| assemble-19.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello |
| assemble-19.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello world |
| assemble-2.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {this is a test} {this is a test} |
| assemble-2.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: value1 value2 |
| assemble-2.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want:  |
| assemble-20.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-20.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-20.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-20.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-20.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-20.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: b |
| assemble-20.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: a d c |
| assemble-21.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-21.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-21.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-21.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-21.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-21.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 3 |
| assemble-21.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-22.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-22.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-22.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-22.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-22.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-22.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-22.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 3 |
| assemble-22.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-23.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-23.10 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-23.11 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: can't unset "a(b)": no such variable |
| assemble-23.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-23.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-23.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected boolean value but got "rubb... |
| assemble-23.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {0 0} {1 1} {0 1} |
| assemble-23.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-23.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-23.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: can't unset "a": no such variable |
| assemble-23.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-24.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-24.10 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-24.11 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-24.12 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: can't unset "a(b)": no such variable |
| assemble-24.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-24.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-24.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected boolean value but got "rubb... |
| assemble-24.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-24.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: variable "::foo::bar" is not local |
| assemble-24.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-24.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-24.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: can't unset "a": no such variable |
| assemble-25.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-25.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-25.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-25.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-25.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-25.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-26.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-26.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-26.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-26.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-26.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-26.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-26.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: a 1 b 4 c 3 |
| assemble-27.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-27.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-27.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-27.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-27.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-27.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-27.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: a 1 c 3 |
| assemble-28.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-28.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-28.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-28.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-28.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-28.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: a 1 b 44 c 3 |
| assemble-29.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-29.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-29.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-29.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected boolean value but got "rubb... |
| assemble-29.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-29.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 |
| assemble-29.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-3.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args:* |
| assemble-3.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args:* |
| assemble-30.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-30.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} \| want: 0 1 |
| assemble-30.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} \| want: 0 {1 {1 whatever}} |
| assemble-30.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} {{invalid... |
| assemble-30.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} {invalid ... |
| assemble-30.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {TCL LOOKUP COMMAND assemble} {invalid command name "assemble"     while ... |
| assemble-31.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-31.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-31.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: assembly code may not contain substi... |
| assemble-31.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: unmatched open brace in list |
| assemble-31.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} {invalid ... |
| assemble-31.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} {invalid ... |
| assemble-31.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {none of the above} one two three ... |
| assemble-4.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {invalid command name "assemble"     wh... |
| assemble-4.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: goodbye |
| assemble-40.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0: 1 {invalid command name "assemble"} {invalid command name "assemble"     whil... |
| assemble-40.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0: 1 {invalid command name "assemble"} {invalid command name "assemble"     whil... |
| assemble-41.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: invalid command name "assemble"     while executing "assemble {   load y   ... |
| assemble-41.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: invalid command name "assemble"     while executing "assemble {   load y   ... |
| assemble-41.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: invalid command name "assemble"     while executing "assemble {   load y   ... |
| assemble-5.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-5.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-5.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-5.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello world |
| assemble-50.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 2 16 4 16 16 52 8 52 16 52 16 40... |
| assemble-52.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "::tcl::unsupported::assemble" \| want:  |
| assemble-6.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-6.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-6.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello |
| assemble-6.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello |
| assemble-7,34 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: -1 1 0 |
| assemble-7.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-7.10 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 1 0 0 |
| assemble-7.11 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 0 |
| assemble-7.12 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 81 |
| assemble-7.13 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 3.141592653589793 |
| assemble-7.13a | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: missing operand at _@_ in expression... |
| assemble-7.13b | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {invalid command name "assemble"     wh... |
| assemble-7.14 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {1 0 1 0} {0 0 1 1} {1 1 0 0} |
| assemble-7.15 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 12 |
| assemble-7.16 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 12 |
| assemble-7.17 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {0 0} {0 1} {0 1} {1 1} |
| assemble-7.18 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: charlie dog |
| assemble-7.19 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: baker charlie |
| assemble-7.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 4 |
| assemble-7.20 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: c |
| assemble-7.21 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 4 |
| assemble-7.22 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: charlie |
| assemble-7.23 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: baker |
| assemble-7.24 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {a b} {c d} {e i} {g h} |
| assemble-7.25 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 256 |
| assemble-7.26 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 456 |
| assemble-7.27 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 111111111 |
| assemble-7.28 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 0 |
| assemble-7.29 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 1 |
| assemble-7.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-7.30 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: that |
| assemble-7.31 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 16 |
| assemble-7.32 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: baker charlie |
| assemble-7.33 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: baker |
| assemble-7.35 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: {1 0} {0 1} |
| assemble-7.36 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: i |
| assemble-7.37 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 7 |
| assemble-7.38 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 25 |
| assemble-7.39 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 42 |
| assemble-7.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-7.41 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: -42 |
| assemble-7.42 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 42 |
| assemble-7.43 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: can't use non-numeric floating-point... |
| assemble-7.43.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: domain error: argument not in valid ... |
| assemble-7.44 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-7.45 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 1 |
| assemble-7.46 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: x |
| assemble-7.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 8 -13 14 6 |
| assemble-7.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 142857 |
| assemble-7.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 9 |
| assemble-7.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: 0 1 |
| assemble-7.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: test 7.3 |
| assemble-7.9a | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: extra characters after close-brace |
| assemble-7.9b | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {invalid command name "assemble"     wh... |
| assemble-8.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-8.10 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.11 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.12 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.13 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.14 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.15 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.16 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.17 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello, world |
| assemble-8.18 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: test |
| assemble-8.19 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: test |
| assemble-8.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-8.20 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: test |
| assemble-8.21 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: test |
| assemble-8.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-8.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-8.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |
| assemble-8.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: able |
| assemble-8.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: able |
| assemble-8.8 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: charlie |
| assemble-8.9 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "set v0 literal0 set v1 literal1 set v2 literal2 set v... |
| assemble-9.1 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-9.2 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: wrong # args* |
| assemble-9.3 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: expected integer but got "rubbish" |
| assemble-9.4 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: operand does not fit in one byte |
| assemble-9.5 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/1: invalid command name "assemble" \| want: operand does not fit in one byte |
| assemble-9.6 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 1/0,2: invalid command name "assemble" \| want: hello |
| assemble-9.7 | `design`: the Tcl bytecode assembler; ztcl has its own bytecode | code 0/0,2: 1 {invalid command name "assemble"} {TCL LOOKUP COMMAND assemble} \| want: ... |

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 4 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### async.test

| Test | Bucket | Result (start) |
|---|---|---|
| async-4.1 | `internals`: the C API of Tcl | code 1/0,2: bad option "marklater": must be create, delete, or mark \| want: test pattern |
| async-4.2 | `internals`: the C API of Tcl | code 1/0,2: bad option "marklater": must be create, delete, or mark \| want: test pattern |
| async-4.3 | `internals`: the C API of Tcl | code 1/0,2: bad option "marklater": must be create, delete, or mark \| want: test pattern |

### autoMkindex.test

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |

### basic.test

| Skipped by | Tests | Bucket |
|---|---|---|
| emptyTest | 27 | `tcl`: tclsh skips it too |
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testcreatecommand | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### binary.test

| Test | Bucket | Result (start) |
|---|---|---|
| binary-64.2 | `bug`: 'binary': the result differs | code 0/0,2: NaN \| want: NaN(*123456789abc) |

| Skipped by | Tests | Bucket |
|---|---|---|
| bigEndian | 76 | `platform`: a constraint of another platform or word size |
| testsetbytearraylength | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 1 | `platform`: a constraint of another platform or word size |

### chanio.test

| Test | Bucket | Result (start) |
|---|---|---|
| chan-io-40.16 | `bug`: channels: the result differs | code 0/0,2: 0 \| want: 1 |
| chan-io-60.1 | `bug`: channels: the result differs | code 1/0,2: can't read "::tcltestlib": no such variable \| want: 1 {gets {} catch {erro... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 354 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfevent | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 8 | `tcl`: tclsh skips it too |
| testchannelevent | 7 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| asyncPipeChan | 3 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| win | 2 | `platform`: a constraint of another platform or word size |
| extensive | 1 | `tcl`: tclsh skips it too |
| nonPortable | 1 | `tcl`: tclsh skips it too |
| testmainthread | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### clock.test

| Test | Bucket | Result (start) |
|---|---|---|
| clock-63.1 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "::tcl::clock::ConvertLocalToUTC" \| want: key "localsec... |

| Skipped by | Tests | Bucket |
|---|---|---|
| (file stopped early, status 0) | 1 | `internals`: a variable or a command inside the clock library of Tcl |
| win | 7 | `platform`: a constraint of another platform or word size |

### cmdAH.test

| Test | Bucket | Result (start) |
|---|---|---|
| cmdAH-29.4 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "/link.file": links are not available in the root... |
| cmdAH-29.4.1 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "/link.dir": links are not available in the root ... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testsetplatform | 145 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 22 | `platform`: a constraint of another platform or word size |
| nonPortable | 8 | `tcl`: tclsh skips it too |
| testchmod | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| filetime64bit | 2 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |

### cmdIL.test

| Test | Bucket | Result (start) |
|---|---|---|
| info-20.6 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| hasIsoLocale | 2 | `internals`: a C test command or package of the Tcl test binary |
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testWithLimit | 1 | `internals`: a C test command or package of the Tcl test binary |
| testobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### cmdInfo.test

| Test | Bucket | Result (start) |
|---|---|---|
| cmdinfo-1.1 | `internals`: the C API of Tcl | code 0/0,2: CmdProc1 original CmdDelProc1 original :: nativeObjectProc2 \| want: CmdPro... |

### cmdMZ.test

| Skipped by | Tests | Bucket |
|---|---|---|
| Unix | 1 | `platform`: a constraint of another platform or word size |

### compExpr-old.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testmathfunctions | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| expr:!ieeeFloatingPoint | 1 | `platform`: needs a machine without IEEE floats |
| longIs32bit | 1 | `platform`: a constraint of another platform or word size |

### compExpr.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testmathfunctions | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### compile.test

| Test | Bucket | Result (start) |
|---|---|---|
| compile-18.1 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.10 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.11 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.12 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: nosuchclass doe... |
| compile-18.13 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: "justanobject" ... |
| compile-18.14 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: unknown method ... |
| compile-18.15 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.16 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.17 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: nosuchobject do... |
| compile-18.18 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: unknown method ... |
| compile-18.19 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.2 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: bad type "?": m... |
| compile-18.21 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.22 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: bad type "?": m... |
| compile-18.23 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.24 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: can't interpret... |
| compile-18.25 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.26 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.27 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: "nosuchproc" is... |
| compile-18.28 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.28.1 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.28.2 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.28.3 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.28.4 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.29 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.3 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.30 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.31 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.32 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: nosuchclass doe... |
| compile-18.33 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: "justanobject" ... |
| compile-18.34 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: unknown method ... |
| compile-18.35 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.36 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.37 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: nosuchobject do... |
| compile-18.38 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: unknown method ... |
| compile-18.39 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.4 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: can't interpret... |
| compile-18.40 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.41 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: nosuchclass doe... |
| compile-18.42 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: "justanobject" ... |
| compile-18.43 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: "constructorles... |
| compile-18.44 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.45 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.46 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: nosuchobject do... |
| compile-18.47 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: "constructorles... |
| compile-18.48 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.5 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.50 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.51 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: nosuchclass doe... |
| compile-18.52 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: "justanobject" ... |
| compile-18.53 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: "constructorles... |
| compile-18.54 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.55 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: wrong # args: s... |
| compile-18.56 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: nosuchobject do... |
| compile-18.57 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::getbytecode" \| want: "constructorles... |
| compile-18.58 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::getbytecode" \| want: literals vari... |
| compile-18.6 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-18.7 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: "nosuchproc" is... |
| compile-18.8 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want: * |
| compile-18.9 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/1: invalid command name "tcl::unsupported::disassemble" \| want: wrong # args: s... |
| compile-20.1 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want:  |
| compile-20.2 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "tcl::unsupported::disassemble" \| want:  |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 9 | `tcl`: tclsh skips it too |
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### coroutine.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testnrelevels | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### dict.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### encoding.test

| Test | Bucket | Result (start) |
|---|---|---|
| encoding-1.1 | `bug`: encodings: the result differs | cleanup: testencoding delete: the encoding command of ztcl does not use the encodings o... |
| encoding-1.2 | `bug`: encodings: the result differs | code 1/0,2: testencoding create: the encoding command of ztcl does not use the encoding... |
| encoding-6.1 | `bug`: encodings: the result differs | code 1/0,2: testencoding create: the encoding command of ztcl does not use the encoding... |
| encoding-6.2 | `bug`: encodings: the result differs | code 1/0,2: testencoding create: the encoding command of ztcl does not use the encoding... |

| Skipped by | Tests | Bucket |
|---|---|---|
| ucs2 | 3 | `platform`: a constraint of another platform or word size |
| testgetdefenc | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| teststringbytes | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### env.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 4 | `platform`: a constraint of another platform or word size |

### error.test

| Test | Bucket | Result (start) |
|---|---|---|
| error-19.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: wrong # args to on clause: must be "... on code variableList script" \| wan... |
| error-7.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: namespace \| want: *BadProc* |

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 8 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### event.test

| Test | Bucket | Result (start) |
|---|---|---|
| event-8.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "::tcltestlib": no such variable \| want: even 6 even 4 odd 41  |
| event-9.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "::tcltestlib": no such variable \| want: even 16 even 6 even 4  |
| event-9.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "::tcltestlib": no such variable \| want: even 16 even 6 odd 41  |
| event-9.3 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "::tcltestlib": no such variable \| want: even 16 even 4 odd 41  |
| event-9.4 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "::tcltestlib": no such variable \| want: even 16  |

| Skipped by | Tests | Bucket |
|---|---|---|
| testfilehandler | 22 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfilewait | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### exec.test

| Test | Bucket | Result (start) |
|---|---|---|
| exec-18.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: cat: '/foo[{blah': No such file or directory \| want: contents |

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 5 | `platform`: a constraint of another platform or word size |
| nonPortable | 4 | `tcl`: tclsh skips it too |

### execute.test

| Test | Bucket | Result (start) |
|---|---|---|
| execute-6.11 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: package "Tcltest" isn't loaded statically \| want: {This is a result: 1} {T... |
| execute-8.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: -code 1 -level 0 -errorstack {INNER {error FOO}} -errorcode NONE -errorinfo... |
| execute-8.6 | `bug`: the setup or the cleanup of the test fails | setup: can't find package tcltest 2.5 |
| execute-8.7 | `bug`: the setup or the cleanup of the test fails | setup: can't find package tcltest 2.5 |

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 77 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| longIs32bit | 3 | `platform`: a constraint of another platform or word size |

### expr-old.test

| Test | Bucket | Result (start) |
|---|---|---|
| expr-old-37.18 | `bug`: 'expr': the result differs | code 1/0,2: empty expression in expression "" \| want: This is a result: 0.0 |
| expr-old-37.3 | `bug`: 'expr': the result differs | code 1/0,2: empty expression in expression "" \| want: This is a result: 0 |
| expr-old-38.2 | `bug`: 'expr': the result differs | code 1/0,2: empty expression in expression "" \| want: 0 |

| Skipped by | Tests | Bucket |
|---|---|---|
| longIs32bit | 10 | `platform`: a constraint of another platform or word size |
| expr:!ieeeFloatingPoint | 3 | `platform`: needs a machine without IEEE floats |
| testmathfunctions | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### expr.test

| Test | Bucket | Result (start) |
|---|---|---|
| expr-29.1 | `bug`: 'expr': the result differs | code 0/0,2: 0 0x0000000000000001 0 0x0000000000000000 0 0x0000000000000000 \| want: 0 0... |
| expr-29.2 | `bug`: 'expr': the result differs | code 0/0,2: 0 0x8000000000000001 0 0x8000000000000000 0 0x8000000000000000 \| want: 0 0... |
| expr-52.1 | `bug`: 'expr': the result differs | code 0/0,2: 0 0 1 0 \| want: 0 0 1 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| longIs32bit | 18 | `platform`: a constraint of another platform or word size |
| testmathfunctions | 11 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| expr:!ieeeFloatingPoint | 5 | `platform`: needs a machine without IEEE floats |

### fCmd.test

| Test | Bucket | Result (start) |
|---|---|---|
| fCmd-18.12 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfa2": links are not available in the root folde... |
| fCmd-18.13 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfa2": links are not available in the root folde... |
| fCmd-18.14 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "/tfa2/b alias": links are not available in the r... |
| fCmd-18.15 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-18.16 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-21.7.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-21.8.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-21.9 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfad1/tfalink": links are not available in the r... |
| fCmd-26.1 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-26.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: could not create new link "tfad2/link": target "../tfad1" doesn't exist \| ... |
| fCmd-26.3 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfad2": links are not available in the root fold... |
| fCmd-28.11 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "abc.link": links are not available in the root f... |
| fCmd-28.12 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "abc.link": links are not available in the root f... |
| fCmd-28.13 | `design`: 'file link' is outside the root folder model of the file ... | setup: could not create new link "abc.link": links are not available in the root folder |
| fCmd-28.15.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "abc.link": links are not available in the root f... |
| fCmd-28.16 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "abc.link": links are not available in the root f... |
| fCmd-28.17 | `design`: 'file link' is outside the root folder model of the file ... | setup: could not create new link "abc.link": links are not available in the root folder |
| fCmd-28.18 | `design`: 'file link' is outside the root folder model of the file ... | setup: could not create new link "abc.link": links are not available in the root folder |
| fCmd-28.20 | `design`: 'file link' is outside the root folder model of the file ... | code 1/1: could not create new link "d1/l2": links are not available in the root folder... |
| fCmd-28.21 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: could not create new link "d1/l2": target "d2" doesn't exist \| want: d2 |
| fCmd-28.22 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: could not create new link "d1/l2": target "d2/d3" doesn't exist \| want: d2/d3 |
| fCmd-28.9 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "abc.link": links are not available in the root f... |
| fCmd-6.24 | `bug`: the setup or the cleanup of the test fails | cleanup: could not set permissions for file "/tmp/ztcl-suite-1733333/35/td1": no such f... |
| fCmd-6.25 | `bug`: the setup or the cleanup of the test fails | cleanup: could not set permissions for file "/tmp/ztcl-suite-1733333/35/td1": no such f... |
| fCmd-6.26 | `bug`: the setup or the cleanup of the test fails | cleanup: could not set permissions for file "/tmp/ztcl-suite-1733333/35/td1/td2": no su... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchmod | 19 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 11 | `platform`: a constraint of another platform or word size |
| xdev | 6 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| dontCopyLinks | 3 | `design`: 'file link' is outside the root folder model of the file capability |
| notNetworkFilesystem | 3 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| emptyTest | 2 | `tcl`: tclsh skips it too |
| knownBug | 1 | `tcl`: tclsh skips it too |
| nonPortable | 1 | `tcl`: tclsh skips it too |
| testsetplatform | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| winLessThan10 | 1 | `platform`: a constraint of another platform or word size |

### fileName.test

| Test | Bucket | Result (start) |
|---|---|---|
| filename-11.13 | `bug`: file names and 'glob': the result differs | code 1/0,2: no files matched glob pattern "~" \| want: /tmp/ztcl-suite-1733333/36 |
| filename-11.17.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.3 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.4 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.7 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.8 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testsetplatform | 133 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 37 | `platform`: a constraint of another platform or word size |
| nonPortable | 7 | `tcl`: tclsh skips it too |
| testtranslatefilename | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### fileSystem.test

| Test | Bucket | Result (start) |
|---|---|---|
| filesystem-1.30.3 | `bug`: file names and 'glob': the result differs | code 0/0,2: 0 0 \| want: 1 1 |
| filesystem-1.53 | `bug`: file names and 'glob': the result differs | code 0/0,2: 1 \| want: 0 |

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 21 | `platform`: a constraint of another platform or word size |
| hasLinks | 16 | `design`: 'file link' is outside the root folder model of the file capability |
| testsimplefilesystem | 10 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfilesystem | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testsetplatform | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### fileSystemEncoding.test

| Test | Bucket | Result (start) |
|---|---|---|
| filesystemEncoding-1.0 | `bug`: the result differs from tclsh 8.6.16 | code 2/0,2: 1 1 \| want: 0 1 |

### for.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 24 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### foreach.test

| Test | Bucket | Result (start) |
|---|---|---|
| foreach-9.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 264 \| want: 1 |

### format.test

| Test | Bucket | Result (start) |
|---|---|---|
| format-20.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: value is a list with a refcount of 1, object pointer at 0x0, internal repre... |

| Skipped by | Tests | Bucket |
|---|---|---|
| longIs32bit | 7 | `platform`: a constraint of another platform or word size |
| wideBiggerThanInt | 2 | `platform`: a constraint of another platform or word size |

### get.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testgetint | 15 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testdoubleobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### history.test

| Test | Bucket | Result (start) |
|---|---|---|
| history-10.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: -2 -2 -2 \| want: 1 2 1 |
| history-10.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: -2 -2 -2 \| want: 1 2 1 |

### http.test

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |
| nonPortable | 1 | `tcl`: tclsh skips it too |

### http11.test

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |

### httpPipeline.test

| Skipped by | Tests | Bucket |
|---|---|---|
| serverNeeded | 1996 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |

### httpold.test

| Skipped by | Tests | Bucket |
|---|---|---|
| (file stopped early, status 0) | 1 | `feature`: the 'http' package |

### indexObj.test

| Test | Bucket | Result (start) |
|---|---|---|
| indexObj-3.1 | `internals`: the C API of Tcl | code 1/0,2: testindexobj check: ztcl has no cached index in a value \| want: 42 |
| indexObj-5.7 | `internals`: the C API of Tcl | code 0/0,2: wrong # args: should be "{fo fum} foo fee fi" \| want: wrong # args: should... |

### info.test

| Test | Bucket | Result (start) |
|---|---|---|
| info-30.13 | `bug`: 'info': the result differs | code 0/0,2: type eval line 3 cmd {info frame 0} level 0 \| want: type source line 1550 ... |
| info-30.14 | `bug`: 'info': the result differs | code 0/0,2:  type eval line 2 cmd {info frame 0} proc ::abra \| want:  type source line... |
| info-38.2 | `bug`: 'info': the result differs | code 0/0,2: 3 {type proc line 5 cmd {info frame $level} proc ::etrace level 0} 2 {type ... |
| info-38.4 | `bug`: 'info': the result differs | code 0/0,2: 4 {type proc line 5 cmd {info frame $level} proc ::etrace level 0} 3 {type ... |
| info-38.6 | `bug`: 'info': the result differs | code 0/0,2: 5 {type proc line 5 cmd {info frame $level} proc ::etrace level 0} 4 {type ... |
| info-38.7 | `bug`: 'info': the result differs | code 0/0,2: 9 {type source line 730 file info.test cmd {info frame $level} proc ::etrac... |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 3 | `tcl`: tclsh skips it too |

### interp.test

| Test | Bucket | Result (start) |
|---|---|---|
| interp-1.2 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "frobox": must be alias, aliases, bgerror, cancel, children, creat... |
| interp-1.7 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "hello": must be alias, aliases, bgerror, cancel, children, create... |
| interp-1.8 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "-froboz": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-1.9 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "-froboz": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-19.6 | `bug`: 'interp': the result differs | code 0/0,2: foo ::foo \| want: ::foo foo |
| interp-21.5 | `bug`: 'interp': the result differs | code 0/0,2: cd encoding exec fconfigure file glob load open pwd socket source tcl:encod... |
| interp-21.8 | `bug`: 'interp': the result differs | code 0/0,2: cd encoding exec fconfigure file glob load open pwd socket source tcl:encod... |
| interp-23.2 | `bug`: 'interp': the result differs | code 0/0,2: {cd encoding exec fconfigure file glob load open pwd socket source tcl:enco... |
| interp-34.4 | `bug`: 'interp': the result differs | code 0/0,2: 3 7 b \| want: 6 4 b |
| interp-34.5 | `bug`: 'interp': the result differs | code 0/0,2: 3 7 b \| want: 6 4 b |
| interp-34.6 | `bug`: 'interp': the result differs | code 0/0,2: 3 7 b \| want: 6 4 b |
| interp-34.7 | `bug`: 'interp': the result differs | code 0/0,2: 7 0 \| want: 4 0 |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 7 | `tcl`: tclsh skips it too |

### io.test

| Test | Bucket | Result (start) |
|---|---|---|
| io-29.36.2 | `bug`: channels: the result differs | code 0/0,2: {<1 line>} {<2 line>} <> {<3 line>} {<1 line>} {<2 line>} {<3 line>} {<1 li... |
| io-40.16 | `bug`: channels: the result differs | code 0/0,2: 0 \| want: 1 |
| io-60.1 | `bug`: channels: the result differs | code 1/0,2: can't read "::tcltestlib": no such variable \| want: 1 {gets ABC catch {err... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 354 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfevent | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 8 | `tcl`: tclsh skips it too |
| testchannelevent | 7 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| nonPortable | 2 | `tcl`: tclsh skips it too |
| win | 2 | `platform`: a constraint of another platform or word size |
| extensive | 1 | `tcl`: tclsh skips it too |
| testmainthread | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### ioCmd.test

| Test | Bucket | Result (start) |
|---|---|---|
| iocmd-21.22 | `bug`: channels: the result differs | code 0/1: a \| want: *invalid argument* |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 99 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| nonPortable | 3 | `tcl`: tclsh skips it too |

### ioTrans.test

| Test | Bucket | Result (start) |
|---|---|---|
| iortrans-ea69b0258a9833cb | `bug`: channels: the result differs | code 1/0,2: unknown namespace "rt83" in namespace delete command \| want: line one |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 37 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### iogt.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 17 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### lindex.test

| Test | Bucket | Result (start) |
|---|---|---|
| lindex-10.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {unmatched open brace in list} \| want: 1 bad\ index\ \"\{\":\ must\ be\ ... |
| lindex-2.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {unmatched open brace in list} \| want: 1 bad\ index\ \"\{\":\ must\ be\ ... |

### link.test

| Test | Bucket | Result (start) |
|---|---|---|
| link-0.1 | `internals`: the C API of Tcl | code 1/0,2: package "Tcltest" isn't loaded statically \| want:  |
| link-2.5 | `internals`: the C API of Tcl | code 0/0,2: 1 {can't set "wide": variable must have wide integer value} 1 \| want: 1 {c... |
| link-7.7 | `internals`: the C API of Tcl | code 0/0,2: 1 {can't set "y": variable must have wide integer value} 778899 \| want: 1 ... |

### listObj.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 4 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 1 | `tcl`: tclsh skips it too |

### load.test

| Skipped by | Tests | Bucket |
|---|---|---|
| pkga.soRequired | 12 | `internals`: a C test package of the Tcl build |
| teststaticpkg | 5 | `internals`: a C test command of the Tcl test binary |
| teststaticpkg_8.x | 5 | `internals`: a C test command of the Tcl test binary |

### lrange.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testpurebytesobj | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### lset.test

| Test | Bucket | Result (start) |
|---|---|---|
| lset-2.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {list element in braces followed by "1" instead of space} \| want: 1 {bad... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### macOSXFCmd.test

| Skipped by | Tests | Bucket |
|---|---|---|
| macosxFileAttr | 14 | `platform`: a constraint of another platform or word size |

### main.test

| Skipped by | Tests | Bucket |
|---|---|---|
| Tcltest | 36 | `internals`: a C test command or package of the Tcl test binary |

### mathop.test

| Test | Bucket | Result (start) |
|---|---|---|
| mathop-25.30 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |

### namespace.test

| Test | Bucket | Result (start) |
|---|---|---|
| namespace-55.2 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "::tcl::unsupported::disassemble" \| want: 1 1 1 * |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testevalobjv | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### nre.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testnrelevels | 23 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### obj.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 84 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| longIs32bit | 5 | `platform`: a constraint of another platform or word size |

### oo.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 14 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| knownBug | 3 | `tcl`: tclsh skips it too |

### ooNext2.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 5 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### package.test

| Test | Bucket | Result (start) |
|---|---|---|
| package-3.26 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {ifneeded test} {EI     ("foreach" body line 3)     invoked from within "... |

### parse.test

| Test | Bucket | Result (start) |
|---|---|---|
| parse-19.1 | `bug`: the setup or the cleanup of the test fails | setup: package "Tcltest" isn't loaded statically |
| parse-19.2 | `bug`: the setup or the cleanup of the test fails | setup: package "Tcltest" isn't loaded statically |
| parse-9.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {can't read "x": no such variable     while executing "set x"} \| want: 1... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testparser | 117 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testparsevarname | 12 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testevalobjv | 10 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testparsevar | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 2 | `tcl`: tclsh skips it too |
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### parseExpr.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testexprparser | 215 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| expr:testexprparser && !ieeeFloatingPoint | 1 | `internals`: a C test command or package of the Tcl test binary |
| expr:testexprparser && ieeeFloatingPoint | 1 | `internals`: a C test command or package of the Tcl test binary |

### pkgMkIndex.test

| Skipped by | Tests | Bucket |
|---|---|---|
| pkga.soRequired | 2 | `internals`: a C test package of the Tcl build |

### platform.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testCPUID | 1 | `internals`: a C test command or package of the Tcl test binary |

### proc.test

| Skipped by | Tests | Bucket |
|---|---|---|
| procbodytest | 9 | `internals`: a C test command or package of the Tcl test binary |

### reg.test

| Test | Bucket | Result (start) |
|---|---|---|
| reg-21.35.execute | `bug`: regular expressions: the match differs | code 0/0,2: 1 { TO foo} foo foo {} \| want: 1 { TO foo} foo o {} |

| Skipped by | Tests | Bucket |
|---|---|---|
| localeRegexp | 100 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| knownBug | 9 | `tcl`: tclsh skips it too |
| nonPortable | 1 | `tcl`: tclsh skips it too |

### regexp.test

| Test | Bucket | Result (start) |
|---|---|---|
| regexp-22.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: 0 {REG_UBRACES REG_UUNSPEC} \| want: *too many colors* |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 3 | `tcl`: tclsh skips it too |

### registry.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 125 | `platform`: a constraint of another platform or word size |

### rename.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testdel | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### resolver.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testinterpresolver | 10 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### result.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testsaveresult | 11 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testsetobjerrorcode | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testseterrorcode | 4 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testreturn | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### safe-stock.test

| Test | Bucket | Result (start) |
|---|---|---|
| safe-stock-7.1 | `feature`: the 'safe' package | code 1/0,2: can't find package http 2 \| want: 2.* |
| safe-stock-7.2 | `feature`: the 'safe' package | code 0/0,2: {$p(:0:)} {$p(:1:)} -- 1 {can't find package http 1} -- {TCLLIB TESTSDIRdum... |
| safe-stock-7.4 | `feature`: the 'safe' package | code 0/0,2: {$p(:0:)} {$p(:1:)} -- 1 {can't find package http 1} -- {TCLLIB TCLLIBTESTS... |

### safe.test

| Test | Bucket | Result (start) |
|---|---|---|
| safe-3.3 | `feature`: the 'safe' package | code 1/0,2: no such file or directory \| want:  |
| safe-3.4 | `feature`: the 'safe' package | code 1/0,2: no such file or directory \| want:  |
| safe-5.4 | `feature`: the 'safe' package | code 0/0,2: 1 {can't find package SafeTestPackage1} 1 {can't find package SafeTestPacka... |
| safe-7.2 | `feature`: the 'safe' package | code 0/0,2: {$p(:0:)} {$p(:1:)} {$p(:2:)} -- 1 {can't find package SafeTestPackage1} --... |
| safe-7.4 | `feature`: the 'safe' package | code 0/0,2: {$p(:0:)} {$p(:1:)} -- 0 1.2.3 -- {TCLLIB TESTSDIRauto0TESTSDIRauto1} -- {}... |
| safe-8.10 | `feature`: the 'safe' package | code 1/0,2: boom \| want: ok |
| safe-9.10 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- {$p(:2:)} {$p(:1:)} -- 0 ok1 0 ok2 -- {TCLLIB TESTSD... |
| safe-9.11 | `feature`: the 'safe' package | code 0/0,2: {$p(:2:)} {$p(:3:)} -- {$p(:3:)} {$p(:2:)} -- 0 1.2.3 0 2.3.4 -- {TCLLIB TE... |
| safe-9.12 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- {$p(:2:)} {$p(:1:)} -- 0 1.2.3 0 2.3.4 -- {TCLLIB TE... |
| safe-9.13 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- 1 {/auto0/auto1 not found in access path} -- 1 {/aut... |
| safe-9.20 | `feature`: the 'safe' package | code 0/0,2: {{$p(:1:)} {$p(:2:)} {$p(:3:)}} -- {{$p(:1:)}} -- 0 0.5 0 1.0 0 2.0 -- {TCL... |
| safe-9.21 | `feature`: the 'safe' package | code 0/0,2: {{$p(:1:)} {$p(:2:)} {$p(:3:)}} -- {{$p(:1:)}} -- {{$p(:3:)} {$p(:4:)} {$p(... |
| safe-9.22 | `feature`: the 'safe' package | code 0/0,2: {{$p(:1:)} {$p(:2:)} {$p(:3:)}} -- {{$p(:1:)}} -- {{$p(:3:)} {$p(:4:)} {$p(... |
| safe-9.23 | `feature`: the 'safe' package | code 0/0,2: {{$p(:1:)} {$p(:2:)} {$p(:3:)}} -- {{$p(:1:)}} -- {{$p(:3:)} {$p(:4:)} {$p(... |
| safe-9.24 | `feature`: the 'safe' package | code 0/0,2: {{$p(:1:)} {$p(:2:)} {$p(:3:)}} -- {{$p(:1:)}} -- {{$p(:3:)} {$p(:4:)} {$p(... |
| safe-9.8 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- 0 ok1 0 ok2 -- {TCLLIB TESTSDIRauto0TESTSDIRauto1 TE... |
| safe-9.9 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- {$p(:2:)} {$p(:1:)} -- 0 ok1 0 ok2 -- {TCLLIB TESTSD... |

| Skipped by | Tests | Bucket |
|---|---|---|
| TcltestPackage | 6 | `internals`: a C test command or package of the Tcl test binary |
| emptyTest | 2 | `tcl`: tclsh skips it too |

### scan.test

| Skipped by | Tests | Bucket |
|---|---|---|
| nonPortable | 1 | `tcl`: tclsh skips it too |

### set-old.test

| Test | Bucket | Result (start) |
|---|---|---|
| set-old-8.49 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 9 entries in table \| want: 9 entries in table, 4 buckets number of buckets... |

### socket.test

| Test | Bucket | Result (start) |
|---|---|---|
| socket-14.5 | `message`: an error where tclsh also gives one, with another message | code 1/1: couldn't open socket: the network policy does not allow the address "192.0.2.... |

| Skipped by | Tests | Bucket |
|---|---|---|
| nonPortable | 1 | `tcl`: tclsh skips it too |
| win | 1 | `platform`: a constraint of another platform or word size |

### string.test

| Test | Bucket | Result (start) |
|---|---|---|
| string-20.7.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: fooUW fooUW foo UW W UW W \| want: fooUV fooUV fooUV UV V UV V |
| string-20.7.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: fooUW fooUW foo UW W UW W \| want: fooUV fooUV fooUV UV V UV V |
| string-20.8.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: fooWX\] fooWX\] foo foo fooWX\] fooWX\] foo foo fooWX\] \| want: fooUV fooU... |
| string-20.8.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: fooWX\] fooWX\] foo foo fooWX\] fooWX\] foo foo fooWX\] \| want: fooUV fooU... |
| string-22.14.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: h \| want: g |
| string-22.14.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: h \| want: g |

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 6 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| utf16 | 2 | `design`: ztcl strings hold full code points, as in Tcl 9; Tcl 8.6 uses UTF-16 surrogates |

### stringComp.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### stringObj.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 75 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### tailcall.test

| Test | Bucket | Result (start) |
|---|---|---|
| tailcall-14.1 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "p" \| want: namespace "::ns" not found |
| tailcall-14.1-bc | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "p" \| want: namespace "::ns" not found |

| Skipped by | Tests | Bucket |
|---|---|---|
| testnrelevels | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### tcltest.test

| Skipped by | Tests | Bucket |
|---|---|---|
| (file stopped early, status 0) | 116 | `feature`: the real 'tcltest' package; the suite runs a stand-in |
| expr:!singleTestInterp notWsl | 1 | `feature`: the real 'tcltest' package; the suite runs a stand-in |

### thread.test

| Skipped by | Tests | Bucket |
|---|---|---|
| drainEventQueue | 34 | `internals`: a C test command or package of the Tcl test binary |

### trace.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testcmdtrace | 11 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 3 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testevalobjv | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 1 | `tcl`: tclsh skips it too |

### unixFCmd.test

| Test | Bucket | Result (start) |
|---|---|---|
| unixFCmd-2.2.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tf2": links are not available in the root folder... |

| Skipped by | Tests | Bucket |
|---|---|---|
| emptyTest | 11 | `tcl`: tclsh skips it too |
| readonlyAttr | 4 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| nonPortable | 3 | `tcl`: tclsh skips it too |
| dontCopyLinks | 1 | `design`: 'file link' is outside the root folder model of the file capability |

### unixForkEvent.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testfork | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### unixInit.test

| Skipped by | Tests | Bucket |
|---|---|---|
| emptyTest | 2 | `tcl`: tclsh skips it too |

### unixNotfy.test

| Skipped by | Tests | Bucket |
|---|---|---|
| unthreaded | 2 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |

### unload.test

| Skipped by | Tests | Bucket |
|---|---|---|
| pkgua.soRequired | 20 | `internals`: a C test command or package of the Tcl test binary |

### uplevel.test

| Test | Bucket | Result (start) |
|---|---|---|
| uplevel-8.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 5 0 \| want: 5 1 |

### upvar.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testupvar | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### utf.test

| Test | Bucket | Result (start) |
|---|---|---|
| getunichar-1.1 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.11 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.12 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.2 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.5 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.6 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.7 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| getunichar-1.8 | `bug`: encodings: the result differs | code 0/0,2: -1 \| want: 65533 |
| utf-1.13.1 | `bug`: encodings: the result differs | code 0/0,2: 0 \| want: 1 |
| utf-2.10 | `bug`: encodings: the result differs | code 0/0,2: 1 \| want: 4 |
| utf-2.11 | `bug`: encodings: the result differs | code 0/0,2: 1 \| want: 4 |
| utf-2.12 | `bug`: encodings: the result differs | code 0/0,2: 1 \| want: 5 |
| utf-2.2 | `bug`: encodings: the result differs | code 0/0,2: 0 \| want: 3 |
| utf-2.6 | `bug`: encodings: the result differs | code 0/0,2: 1 \| want: 2 |
| utf-6.1 | `bug`: encodings: the result differs | code 0/0,2: 2 \| want: 1 |
| utf-6.100 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.101 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 2 |
| utf-6.102 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.103 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 2 |
| utf-6.104 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.105 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.106 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 3 |
| utf-6.107 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.108 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.109 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 3 |
| utf-6.110 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.111 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.112.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.113.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 4 |
| utf-6.114 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.115 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.116.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.117.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 4 |
| utf-6.118 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.119 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.120 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.121 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.122 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.123.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 3 |
| utf-6.124.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 3 |
| utf-6.125.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 3 |
| utf-6.126.1 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 3 |
| utf-6.96 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.97 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 0 |
| utf-6.98 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 1 |
| utf-6.99 | `bug`: encodings: the result differs | code 1/0,2: wrong # args: should be "testutfnext string" \| want: 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| ucs2 | 57 | `platform`: a constraint of another platform or word size |
| utf16 | 15 | `design`: ztcl strings hold full code points, as in Tcl 9; Tcl 8.6 uses UTF-16 surrogates |
| teststringobj | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| pre388 | 2 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| pairsTo4bytes | 1 | `internals`: a C test command or package of the Tcl test binary |

### util.test

| Test | Bucket | Result (start) |
|---|---|---|
| util-14.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: -NaN \| want: -NaN(3456789abcdef) |

| Skipped by | Tests | Bucket |
|---|---|---|
| testdoubledigits | 126 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testprint | 6 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testconcatobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### var.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testsetnoerr | 12 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 3 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testgetvarfullname | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testupvar | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### winConsole.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 1 | `platform`: a constraint of another platform or word size |

### winDde.test

| Skipped by | Tests | Bucket |
|---|---|---|
| dde | 49 | `platform`: Windows only |
| win | 1 | `platform`: a constraint of another platform or word size |

### winFCmd.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 170 | `platform`: a constraint of another platform or word size |
| nt | 4 | `platform`: a constraint of another platform or word size |
| winVista | 3 | `platform`: Windows only |
| nonPortable | 1 | `tcl`: tclsh skips it too |

### winFile.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 11 | `platform`: a constraint of another platform or word size |

### winNotify.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 14 | `platform`: a constraint of another platform or word size |

### winPipe.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 56 | `platform`: a constraint of another platform or word size |

### winTime.test

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 2 | `platform`: a constraint of another platform or word size |
| testwinclock | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### zlib.test

| Test | Bucket | Result (start) |
|---|---|---|
| zlib-10.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: error {invalid compressed data} \| want: error {invalid block type} |
| zlib-10.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: error {invalid compressed data} \| want: error {invalid block type} |
| zlib-8.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: zlib push does not read a channel with -blocking 0 yet-->0 \| want: 81920--... |
| zlib-9.10 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: error {invalid compressed data} \| want: error {invalid stored block lengths} |
| zlib-9.9 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: error {invalid compressed data} \| want: error {invalid block type} |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |
