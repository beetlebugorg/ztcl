# Tcl 8.6.16 suite results

`./dev suite pages` makes this page. Do not edit it by hand. Run on 2026-12-09 at commit `d40668a7`, with the suite runner `zig-out/bin/ztcl-suite` (ReleaseSafe) on all 152 test files. `docs/dev/suite-tests.tsv` has one line for each test.

A test is applicable when it is outside the buckets `design`, `platform`, `internals`, and `tcl`. The goal of issue 244 is a pass for each applicable test.

## Totals

| Run | Total | Pass | Fail | Skip | Unreached |
|---|---|---|---|---|---|
| Interpreter | 47,064 | 39,628 | 1,059 | 6,258 | 119 |
| JIT (`-j`) | 47,064 | 39,628 | 1,059 | 6,258 | 119 |

Unreached is the test count of `tools/suite/suite-scope.tsv` minus the tests that ran: the file stopped before them.

## Tcl 9.1.0

`tools/suite.sh -t core-9-1-0` runs the 37 core test files of Tcl 9.1.0 with `--tcl 9.1`. `docs/dev/suite-counts-9.tsv` has the pass count of each file, and the scheduled CI run checks them. The counts do not compare with the counts of 8.6.16: the files differ.

| Run | Pass |
|---|---|
| Interpreter | 12,712 |
| JIT (`-j`) | 12,712 |

## Buckets

The tests of the interpreter run that do not pass, by bucket.

| Bucket | Meaning | Tests |
|---|---|---|
| `bug` | A bug in ztcl | 443 |
| `feature` | A missing feature or option | 307 |
| `message` | An error message or -errorcode differs | 32 |
| `internals` | Needs Tcl internals (C test commands, memory debugging) | 3,168 |
| `design` | Absent by design | 495 |
| `platform` | Platform only | 741 |
| `tcl` | Skipped by tclsh too (knownBug, emptyTest, and others) | 2,250 |
| `untriaged` | Not triaged yet | 0 |

Applicable tests: 40,410. Pass rate of the applicable tests: 98.1 %.

## Reasons

The tests of the buckets `bug`, `feature`, `message`, and `untriaged`, by the reason of their rule in `tools/suite/suite-buckets.tsv`.

| Bucket | Reason | Tests |
|---|---|---|
| `bug` | the result differs from tclsh 8.6.16 | 195 |
| `bug` | 'info': the result differs | 29 |
| `bug` | the setup or the cleanup of the test fails | 28 |
| `bug` | channels: the result differs | 27 |
| `bug` | 'interp': the result differs | 25 |
| `bug` | 'expr': the result differs | 21 |
| `bug` | 'trace': the result differs | 20 |
| `bug` | file names and 'glob': the result differs | 19 |
| `bug` | safe interpreters: hidden commands and their messages | 14 |
| `bug` | the recursion limit and its message | 11 |
| `bug` | 'binary': the result differs | 10 |
| `bug` | 'clock': the result differs | 8 |
| `bug` | namespaces: the result differs | 8 |
| `bug` | regular expressions: the match differs | 8 |
| `bug` | the standard channels are not in the channel table | 8 |
| `bug` | encodings: the result differs | 7 |
| `bug` | regular expressions: the error class of a bad pattern | 5 |
| `feature` | the real 'tcltest' package; the suite runs a stand-in | 157 |
| `feature` | the REG_U flags of 'regexp -about' | 43 |
| `feature` | the 'http' package | 43 |
| `feature` | the 'safe' package | 30 |
| `feature` | the 'interp' subcommands bgerror, cancel, debug, limit, share, and transfer | 10 |
| `feature` | 'tcl::pkgconfig' | 9 |
| `feature` | the 'msgcat' package | 8 |
| `feature` | a library package of Tcl: safe, msgcat, http, the package index, tcl::tm, or opt | 6 |
| `feature` | ztcl has no zlib::pkgconfig, so the test file cannot read the version of zlib | 1 |
| `message` | an error where tclsh also gives one, with another message | 32 |

## Internals by test command

The tests of the bucket `internals`, by the command of the Tcl test binary that blocks them (issue 480). The path is from `tools/suite/suite-internals.tsv`: `C package` is Tcl's own test command, built as a C package on the stubs of ztcl; `runner` is a stand-in in `tools/build/suite_cmds.zig`; `design` tests check the internal layout of Tcl. The other commands are in one line, and a test with no command name is in the line of its file.

| Command | Tests | Path | What the tests check |
|---|---|---|---|
| `testchannel` | 861 | C package | The state of the channel layer: buffered bytes, queued output, reference counts, and the cut and splice of a channel between threads. |
| `testhashsystemhash` | 299 | C package | Hash tables of the C API with a custom key type. |
| `testsetplatform` | 282 | runner | The file name rules of Windows on Unix: 'file join', 'file split', and 'glob' of another platform. |
| `testobj` | 243 | C package | Tcl_Obj types, reference counts, and shimmering through the C API. |
| `testexprparser` | 217 | C package | The token tree of Tcl_ParseExpr. |
| `testutfnext` | 152 | C package | Tcl_UtfNext on bytes that are not valid UTF-8. |
| `testdoubledigits` | 126 | C package | The digit generation of TclDoubleDigits, an internal stub. |
| `testparser` | 117 | C package | The token tree of Tcl_ParseCommand. |
| `testutfprev` | 103 | C package | Tcl_UtfPrev on bytes that are not valid UTF-8. |
| `testdstring` | 54 | C package | Tcl_DString of the C API. |
| `testbytestring` | 45 | C package | Byte arrays with bytes that are not valid UTF-8. |
| `Tcltest` | 36 | C package | A test that needs any command of the Tcl test binary. |
| `testindexobj` | 35 | C package | Tcl_GetIndexFromObj and its cache in the Tcl_Obj. |
| `drainEventQueue` | 34 | C package | The event queue of the main thread, through 'testthread event' of the Tcl test binary. |
| `testnrelevels` | 33 | design | The depth of the native C stack of Tcl's non-recursive engine (NRE). ztcl has no NRE. |
| `testlink` | 29 | C package | Tcl_LinkVar of C variables. |
| `testevent` | 25 | C package | Tcl_QueueEvent at the head, the tail, or a mark of the queue. |
| `testchmod` | 24 | runner | A change of the permission bits of a file, for the setup of a test. |
| `testfilehandler` | 22 | C package | Tcl_CreateFileHandler on pipes. |
| `testmathfunctions` | 21 | C package | Math functions that C code makes with Tcl_CreateMathFunc. |
| `pkgua.soRequired` | 20 | C package | The C test package pkgua for 'load' and 'unload'. |
| `testfevent` | 18 | C package | Events that run in a second interpreter. |
| `testregexp` | 16 | runner | 'testregexp' exists in tools/build/suite_cmds.zig. The flag REG_EXPECT, the place where a partial match ends, has no stand-in. |
| other, clock.test | 4 | C package | Tests of the C API in a file of the bucket. |
| other, result.test | 3 | C package | Tests of the C API in a file of the bucket. |
| other, utf.test | 1 | C package | Tests of the C API in a file of the bucket. |
| 57 other commands | 347 | C package | Other functions of the C API, one command for each. |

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
| assocd.test | na | 11 | 0 | 0 | 11 | 0 | 0 | 0 | 11 |
| async.test | na | 12 | 0 | 0 | 12 | 0 | 0 | 0 | 12 |
| autoMkindex.test | decide | 11 | 10 | 0 | 1 | 0 | 10 | 0 | 1 |
| basic.test | in | 146 | 104 | 8 | 34 | 0 | 104 | 8 | 34 |
| binary.test | in | 717 | 627 | 11 | 79 | 0 | 627 | 11 | 79 |
| case.test | in | 15 | 15 | 0 | 0 | 0 | 15 | 0 | 0 |
| chan.test | decide | 41 | 41 | 0 | 0 | 0 | 41 | 0 | 0 |
| chanio.test | decide | 777 | 375 | 14 | 388 | 0 | 375 | 14 | 388 |
| clock.test | decide | 8,532 | 8,511 | 13 | 7 | 1 | 8,511 | 13 | 7 |
| cmdAH.test | decide | 323 | 132 | 11 | 180 | 0 | 132 | 11 | 180 |
| cmdIL.test | in | 146 | 137 | 3 | 6 | 0 | 137 | 3 | 6 |
| cmdInfo.test | na | 12 | 0 | 0 | 12 | 0 | 0 | 0 | 12 |
| cmdMZ.test | in | 92 | 91 | 0 | 1 | 0 | 91 | 0 | 1 |
| compExpr-old.test | in | 190 | 183 | 0 | 7 | 0 | 183 | 0 | 7 |
| compExpr.test | in | 80 | 76 | 0 | 4 | 0 | 76 | 0 | 4 |
| compile.test | in | 171 | 96 | 64 | 11 | 0 | 96 | 64 | 11 |
| concat.test | in | 9 | 9 | 0 | 0 | 0 | 9 | 0 | 0 |
| config.test | decide | 9 | 0 | 9 | 0 | 0 | 0 | 9 | 0 |
| coroutine.test | in | 59 | 56 | 0 | 3 | 0 | 56 | 0 | 3 |
| dcall.test | na | 6 | 0 | 0 | 6 | 0 | 0 | 0 | 6 |
| dict.test | in | 342 | 333 | 7 | 2 | 0 | 333 | 7 | 2 |
| dstring.test | na | 44 | 0 | 0 | 44 | 0 | 0 | 0 | 44 |
| encoding.test | decide | 101 | 83 | 0 | 18 | 0 | 83 | 0 | 18 |
| env.test | decide | 26 | 9 | 13 | 4 | 0 | 9 | 13 | 4 |
| error.test | in | 317 | 306 | 3 | 8 | 0 | 306 | 3 | 8 |
| eval.test | in | 12 | 12 | 0 | 0 | 0 | 12 | 0 | 0 |
| event.test | decide | 66 | 35 | 2 | 29 | 0 | 35 | 2 | 29 |
| exec.test | decide | 100 | 88 | 3 | 9 | 0 | 88 | 3 | 9 |
| execute.test | in | 157 | 73 | 4 | 80 | 0 | 73 | 4 | 80 |
| expr-old.test | in | 460 | 438 | 6 | 16 | 0 | 438 | 6 | 16 |
| expr.test | in | 14,185 | 14,136 | 15 | 34 | 0 | 14,136 | 15 | 34 |
| fCmd.test | decide | 256 | 172 | 36 | 47 | 1 | 172 | 36 | 47 |
| fileName.test | decide | 300 | 105 | 17 | 178 | 0 | 105 | 17 | 178 |
| fileSystem.test | decide | 137 | 71 | 7 | 59 | 0 | 71 | 7 | 59 |
| fileSystemEncoding.test | decide | 1 | 0 | 1 | 0 | 0 | 0 | 1 | 0 |
| for-old.test | in | 9 | 9 | 0 | 0 | 0 | 9 | 0 | 0 |
| for.test | in | 88 | 64 | 0 | 24 | 0 | 64 | 0 | 24 |
| foreach.test | in | 43 | 42 | 1 | 0 | 0 | 42 | 1 | 0 |
| format.test | in | 266 | 255 | 2 | 9 | 0 | 255 | 2 | 9 |
| get.test | in | 22 | 6 | 0 | 16 | 0 | 6 | 0 | 16 |
| history.test | decide | 62 | 60 | 2 | 0 | 0 | 60 | 2 | 0 |
| http.test | decide | 75 | 73 | 0 | 2 | 0 | 73 | 0 | 2 |
| http11.test | decide | 43 | 0 | 42 | 1 | 0 | 0 | 42 | 1 |
| httpPipeline.test | decide | 1,996 | 0 | 0 | 1,996 | 0 | 0 | 0 | 1,996 |
| httpold.test | decide | 32 | 31 | 0 | 0 | 1 | 31 | 0 | 0 |
| if-old.test | in | 33 | 33 | 0 | 0 | 0 | 33 | 0 | 0 |
| if.test | in | 73 | 73 | 0 | 0 | 0 | 73 | 0 | 0 |
| incr-old.test | in | 14 | 14 | 0 | 0 | 0 | 14 | 0 | 0 |
| incr.test | in | 66 | 66 | 0 | 0 | 0 | 66 | 0 | 0 |
| indexObj.test | na | 45 | 0 | 0 | 45 | 0 | 0 | 0 | 45 |
| info.test | in | 266 | 234 | 29 | 3 | 0 | 234 | 29 | 3 |
| init.test | decide | 36 | 33 | 3 | 0 | 0 | 33 | 3 | 0 |
| interp.test | decide | 352 | 279 | 60 | 13 | 0 | 279 | 60 | 13 |
| io.test | decide | 830 | 423 | 20 | 387 | 0 | 423 | 20 | 387 |
| ioCmd.test | decide | 348 | 242 | 4 | 102 | 0 | 242 | 4 | 102 |
| ioTrans.test | decide | 106 | 68 | 1 | 37 | 0 | 68 | 1 | 37 |
| iogt.test | decide | 17 | 0 | 0 | 17 | 0 | 0 | 0 | 17 |
| join.test | in | 10 | 10 | 0 | 0 | 0 | 10 | 0 | 0 |
| lindex.test | in | 83 | 81 | 2 | 0 | 0 | 81 | 2 | 0 |
| link.test | na | 29 | 0 | 0 | 29 | 0 | 0 | 0 | 29 |
| linsert.test | in | 28 | 28 | 0 | 0 | 0 | 28 | 0 | 0 |
| list.test | in | 78 | 77 | 1 | 0 | 0 | 77 | 1 | 0 |
| listObj.test | in | 47 | 42 | 0 | 5 | 0 | 42 | 0 | 5 |
| llength.test | in | 6 | 6 | 0 | 0 | 0 | 6 | 0 | 0 |
| lmap.test | in | 66 | 66 | 0 | 0 | 0 | 66 | 0 | 0 |
| load.test | decide | 30 | 0 | 8 | 22 | 0 | 0 | 8 | 22 |
| lrange.test | in | 34 | 32 | 0 | 2 | 0 | 32 | 0 | 2 |
| lrepeat.test | in | 12 | 12 | 0 | 0 | 0 | 12 | 0 | 0 |
| lreplace.test | in | 1,787 | 1,787 | 0 | 0 | 0 | 1,787 | 0 | 0 |
| lsearch.test | in | 118 | 116 | 2 | 0 | 0 | 116 | 2 | 0 |
| lset.test | in | 89 | 87 | 1 | 1 | 0 | 87 | 1 | 1 |
| lsetComp.test | in | 19 | 19 | 0 | 0 | 0 | 19 | 0 | 0 |
| macOSXFCmd.test | na | 14 | 0 | 0 | 14 | 0 | 0 | 0 | 14 |
| macOSXLoad.test | na | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| main.test | decide | 67 | 14 | 17 | 36 | 0 | 14 | 17 | 36 |
| mathop.test | in | 349 | 348 | 1 | 0 | 0 | 348 | 1 | 0 |
| misc.test | in | 301 | 1 | 1 | 299 | 0 | 1 | 1 | 299 |
| msgcat.test | decide | 109 | 101 | 8 | 0 | 0 | 101 | 8 | 0 |
| namespace-old.test | in | 126 | 126 | 0 | 0 | 0 | 126 | 0 | 0 |
| namespace.test | in | 313 | 300 | 10 | 3 | 0 | 300 | 10 | 3 |
| notify.test | na | 23 | 0 | 0 | 23 | 0 | 0 | 0 | 23 |
| nre.test | in | 28 | 5 | 0 | 23 | 0 | 5 | 0 | 23 |
| obj.test | na | 92 | 3 | 0 | 89 | 0 | 3 | 0 | 89 |
| oo.test | in | 306 | 289 | 0 | 17 | 0 | 289 | 0 | 17 |
| ooNext2.test | in | 62 | 57 | 0 | 5 | 0 | 57 | 0 | 5 |
| opt.test | decide | 31 | 31 | 0 | 0 | 0 | 31 | 0 | 0 |
| package.test | decide | 402 | 400 | 2 | 0 | 0 | 400 | 2 | 0 |
| parse.test | in | 271 | 114 | 5 | 152 | 0 | 114 | 5 | 152 |
| parseExpr.test | in | 284 | 67 | 0 | 217 | 0 | 67 | 0 | 217 |
| parseOld.test | in | 158 | 154 | 1 | 3 | 0 | 154 | 1 | 3 |
| pid.test | decide | 5 | 5 | 0 | 0 | 0 | 5 | 0 | 0 |
| pkgMkIndex.test | decide | 27 | 25 | 0 | 2 | 0 | 25 | 0 | 2 |
| platform.test | decide | 6 | 5 | 0 | 1 | 0 | 5 | 0 | 1 |
| proc-old.test | in | 74 | 68 | 6 | 0 | 0 | 68 | 6 | 0 |
| proc.test | in | 38 | 29 | 0 | 9 | 0 | 29 | 0 | 9 |
| pwd.test | decide | 3 | 3 | 0 | 0 | 0 | 3 | 0 | 0 |
| reg.test | in | 1,141 | 959 | 72 | 110 | 0 | 959 | 72 | 110 |
| regexp.test | in | 244 | 240 | 1 | 3 | 0 | 240 | 1 | 3 |
| regexpComp.test | in | 179 | 179 | 0 | 0 | 0 | 179 | 0 | 0 |
| registry.test | na | 125 | 0 | 0 | 125 | 0 | 0 | 0 | 125 |
| rename.test | in | 19 | 10 | 1 | 8 | 0 | 10 | 1 | 8 |
| resolver.test | na | 10 | 0 | 0 | 10 | 0 | 0 | 0 | 10 |
| result.test | na | 26 | 1 | 3 | 22 | 0 | 1 | 3 | 22 |
| safe-stock.test | decide | 4 | 1 | 3 | 0 | 0 | 1 | 3 | 0 |
| safe.test | decide | 102 | 61 | 33 | 8 | 0 | 61 | 33 | 8 |
| scan.test | in | 181 | 180 | 0 | 1 | 0 | 180 | 0 | 1 |
| security.test | decide | 1 | 1 | 0 | 0 | 0 | 1 | 0 | 0 |
| set-old.test | in | 153 | 151 | 2 | 0 | 0 | 151 | 2 | 0 |
| set.test | in | 64 | 63 | 0 | 1 | 0 | 63 | 0 | 1 |
| socket.test | decide | 106 | 84 | 6 | 16 | 0 | 84 | 6 | 16 |
| source.test | decide | 23 | 23 | 0 | 0 | 0 | 23 | 0 | 0 |
| split.test | in | 17 | 16 | 1 | 0 | 0 | 16 | 1 | 0 |
| stack.test | decide | 3 | 1 | 2 | 0 | 0 | 1 | 2 | 0 |
| string.test | in | 1,266 | 1,248 | 0 | 18 | 0 | 1,248 | 0 | 18 |
| stringComp.test | in | 279 | 278 | 0 | 1 | 0 | 278 | 0 | 1 |
| stringObj.test | na | 75 | 0 | 0 | 75 | 0 | 0 | 0 | 75 |
| subst.test | in | 63 | 60 | 2 | 1 | 0 | 60 | 2 | 1 |
| switch.test | in | 113 | 111 | 2 | 0 | 0 | 111 | 2 | 0 |
| tailcall.test | in | 37 | 20 | 9 | 8 | 0 | 20 | 9 | 8 |
| tcltest.test | decide | 159 | 2 | 40 | 1 | 116 | 2 | 40 | 1 |
| thread.test | decide | 52 | 18 | 0 | 34 | 0 | 18 | 0 | 34 |
| timer.test | decide | 54 | 54 | 0 | 0 | 0 | 54 | 0 | 0 |
| tm.test | decide | 21 | 21 | 0 | 0 | 0 | 21 | 0 | 0 |
| trace.test | in | 295 | 258 | 20 | 17 | 0 | 258 | 20 | 17 |
| unixFCmd.test | decide | 49 | 21 | 9 | 19 | 0 | 21 | 9 | 19 |
| unixFile.test | decide | 7 | 0 | 0 | 7 | 0 | 0 | 0 | 7 |
| unixForkEvent.test | na | 1 | 0 | 0 | 1 | 0 | 0 | 0 | 1 |
| unixInit.test | decide | 8 | 3 | 3 | 2 | 0 | 3 | 3 | 2 |
| unixNotfy.test | decide | 4 | 2 | 0 | 2 | 0 | 2 | 0 | 2 |
| unknown.test | in | 7 | 7 | 0 | 0 | 0 | 7 | 0 | 0 |
| unload.test | decide | 27 | 7 | 0 | 20 | 0 | 7 | 0 | 20 |
| uplevel.test | in | 57 | 56 | 1 | 0 | 0 | 56 | 1 | 0 |
| upvar.test | in | 65 | 54 | 3 | 8 | 0 | 54 | 3 | 8 |
| utf.test | in | 498 | 137 | 7 | 354 | 0 | 137 | 7 | 354 |
| util.test | in | 2,291 | 2,130 | 17 | 144 | 0 | 2,130 | 17 | 144 |
| var.test | in | 110 | 83 | 7 | 20 | 0 | 83 | 7 | 20 |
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
| zlib.test | decide | 73 | 13 | 58 | 2 | 0 | 13 | 58 | 2 |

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

### assocd.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testgetassocdata | 4 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testsetassocdata | 4 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testdelassocdata | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### async.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testasync | 12 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### autoMkindex.test

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |

### basic.test

| Test | Bucket | Result (start) |
|---|---|---|
| basic-15.2 | `bug`: the setup or the cleanup of the test fails | cleanup: unknown namespace "n" in namespace delete command |
| basic-18.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {can't rename to "george::martha": command already exists} \| want: 1 {ca... |
| basic-46.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {DONE } \| want: 1 {invoked "continue" outside of a loop     while execut... |
| basic-46.2 | `message`: an error where tclsh also gives one, with another message | code 1/1: hello invoked "break" outside of a loop \| want: hello invoked "break" outsid... |
| basic-46.3 | `message`: an error where tclsh also gives one, with another message | code 1/1: invoked "break" outside of a loop \| want: invoked "break" outside of a loop ... |
| basic-46.4 | `message`: an error where tclsh also gives one, with another message | code 1/1: invoked "break" outside of a loop \| want: invoked "break" outside of a loop ... |
| basic-46.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: command returned bad code: 2     while executing "return -code retu... |
| basic-50.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 2 {} \| want: 0 {} |

| Skipped by | Tests | Bucket |
|---|---|---|
| emptyTest | 27 | `tcl`: tclsh skips it too |
| testcmdtoken | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testcreatecommand | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### binary.test

| Test | Bucket | Result (start) |
|---|---|---|
| binary-13.13 | `bug`: 'binary': the result differs | code 0/0,2:   ÂÃ¿ \| want: Ã¿Ã¿Ã¿ |
| binary-36.1 | `message`: an error where tclsh also gives one, with another message | code 1/1: not enough arguments for all format specifiers \| want: bad field specifier "u" |
| binary-40.3 | `bug`: 'binary': the result differs | code 0/0,2: 1 NaN \| want: 1 -NaN* |
| binary-40.4 | `bug`: 'binary': the result differs | code 0/0,2: 1 NaN \| want: 1 -NaN* |
| binary-53.12 | `bug`: 'binary': the result differs | code 0/0,2: Ã¿Â   \| want: Ã¿Ã¿Ã¿ |
| binary-53.13 | `bug`: 'binary': the result differs | code 0/0,2:   ÂÃ¿ \| want: Ã¿Ã¿Ã¿ |
| binary-63.2 | `bug`: 'binary': the result differs | code 0/0,2: 0x7ff0000000000000 \| want: 0xfff0000000000000 |
| binary-63.3 | `bug`: 'binary': the result differs | code 1/0,2: expected floating-point number but got "NaN(3123456789aBc)" \| want: 0x7ff3... |
| binary-63.4 | `bug`: 'binary': the result differs | code 1/0,2: expected floating-point number but got "NaN( 3123456789aBc)" \| want: 0x7ff... |
| binary-64.2 | `bug`: 'binary': the result differs | code 0/0,2: NaN \| want: NaN(*123456789abc) |
| binary-76.1 | `bug`: 'binary': the result differs | code 1/0,2: couldn't open "/dev/null": no such file or directory \| want: 3 |

| Skipped by | Tests | Bucket |
|---|---|---|
| bigEndian | 76 | `platform`: a constraint of another platform or word size |
| testsetbytearraylength | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 1 | `platform`: a constraint of another platform or word size |

### chanio.test

| Test | Bucket | Result (start) |
|---|---|---|
| chan-io-14.2 | `bug`: channels: the result differs | code 0/0,2: {} {} {} \| want: line line none |
| chan-io-14.3 | `bug`: channels: the result differs | cleanup: can not find channel named "file217" |
| chan-io-14.4 | `bug`: channels: the result differs | cleanup: can not find channel named "file218" |
| chan-io-14.5 | `bug`: the standard channels are not in the channel table | code 0/0,2: {can not find channel named "stdin"} {can not find channel named "stdin"} {... |
| chan-io-14.6 | `bug`: the standard channels are not in the channel table | code 0/0,2: {} {can not find channel named "stdout"} {} \| want: {} {} {can not find ch... |
| chan-io-14.7 | `bug`: the standard channels are not in the channel table | code 0/0,2: {} {can not find channel named "stderr"} {} \| want: {} {} {can not find ch... |
| chan-io-20.5 | `message`: an error where tclsh also gives one, with another message | code 1/1:  \| want: 777 |
| chan-io-28.2 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| chan-io-29.35 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| chan-io-52.10 | `bug`: channels: the result differs | code 0/0,2: 3 \| want: 5 |
| chan-io-52.11 | `bug`: channels: the result differs | code 0/0,2: 5 \| want: 3 |
| chan-io-52.7 | `bug`: channels: the result differs | code 2/0,2: 0 0 \| want: 0 0 ok |
| chan-io-53.7 | `bug`: channels: the result differs | cleanup: can not find channel named "file688" |
| chan-io-61.1 | `bug`: channels: the result differs | code 0/0,2: 77 {} 77 \| want: 77 = 23431 |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 354 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfevent | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 8 | `tcl`: tclsh skips it too |
| testchannelevent | 7 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| asyncPipeChan | 3 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| win | 2 | `platform`: a constraint of another platform or word size |
| extensive | 1 | `tcl`: tclsh skips it too |
| makeFileInHome | 1 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| nonPortable | 1 | `tcl`: tclsh skips it too |
| testbytestring | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testmainthread | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### clock.test

| Test | Bucket | Result (start) |
|---|---|---|
| clock-32.1 | `bug`: 'clock': the result differs | code 0/0,2: formatting -6857222400: 1752-247 should be 1752-258 scanning 1752-258: -685... |
| clock-56.1 | `internals`: a variable inside the clock library of Tcl | setup: can't read "::tcl::clock::ZoneinfoPaths": no such variable |
| clock-56.2 | `internals`: a variable inside the clock library of Tcl | setup: can't read "::tcl::clock::ZoneinfoPaths": no such variable |
| clock-56.3 | `internals`: a variable inside the clock library of Tcl | setup: can't read "::tcl::clock::ZoneinfoPaths": no such variable |
| clock-56.4 | `internals`: a variable inside the clock library of Tcl | setup: can't read "::tcl::clock::ZoneinfoPaths": no such variable |
| clock-58.1 | `bug`: 'clock': the result differs | code 0/0,2:  1872-12-31 converts to 12/31/1872 and should be \u897f\u66a61872\u5e7412\u... |
| clock-59.1 | `bug`: 'clock': the result differs | code 0/0,2: pzone Z hour 0 ps1 is 946702800 mzone Z ms1 is 946702800 pzone A hour 1 ps1... |
| clock-59.2 | `bug`: 'clock': the result differs | code 0/0,2: 1 {0 (1700007080 != 1700000000 for 2023-11-15 00:13:20 +02)} 1 {0 (17000070... |
| clock-62.1 | `bug`: 'clock': the result differs | setup: invalid command name "::tcl::clock::ClearCaches" |
| clock-63.1 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "::tcl::clock::ConvertLocalToUTC" \| want: key "localsec... |
| clock-66.1 | `bug`: 'clock': the result differs | setup: invalid command name "::tcl::clock::ClearCaches" |
| clock-67.4 | `bug`: 'clock': the result differs | code 0/0,2: 0 1 \| want: 1 1 |
| clock-67.5 | `bug`: 'clock': the result differs | code 1/0,2: input string does not match supplied format \| want: 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| (file stopped early, status 0) | 1 | `internals`: a variable or a command inside the clock library of Tcl |
| win | 7 | `platform`: a constraint of another platform or word size |

### cmdAH.test

| Test | Bucket | Result (start) |
|---|---|---|
| cmdAH-19.11 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 \| want: 0 |
| cmdAH-25.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 \| want: 0 |
| cmdAH-29.4 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "/link.file": links are not available in the root... |
| cmdAH-29.4.1 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "/link.dir": links are not available in the root ... |
| cmdAH-31.10 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can not find channel named "file27" \| want:  |
| cmdAH-31.11 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "file" \| want: {} file27 |
| cmdAH-31.12 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "file" \| want: file27 stdout |
| cmdAH-31.13 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "close" \| want: stdout |
| cmdAH-31.6 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "file" \| want:  |
| cmdAH-31.8 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "file" \| want: file27 file27 |
| cmdAH-31.9 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "file" \| want: file27 stdout |

| Skipped by | Tests | Bucket |
|---|---|---|
| testsetplatform | 145 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 22 | `platform`: a constraint of another platform or word size |
| nonPortable | 8 | `tcl`: tclsh skips it too |
| testchmod | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### cmdIL.test

| Test | Bucket | Result (start) |
|---|---|---|
| cmdIL-3.15 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {comparison error} {comparison error     while executing "error "comparis... |
| cmdIL-4.36 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 256 32 257 \| want: 257 32 256 |
| info-20.6 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| hasIsoLocale | 2 | `internals`: a C test command or package of the Tcl test binary |
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testWithLimit | 1 | `internals`: a C test command or package of the Tcl test binary |
| testobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### cmdInfo.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testcmdinfo | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testcmdtoken | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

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
| compile-13.2 | `bug`: the recursion limit and its message | setup: the recursion limit of this interpreter is 600 |
| compile-13.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 1 1 1 \| want:  |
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

### config.test

| Test | Bucket | Result (start) |
|---|---|---|
| pkgconfig-1.1 | `feature`: 'tcl::pkgconfig' | code 1/0,2: invalid command name "::tcl::pkgconfig" \| want: 64bit bindir,install bindi... |
| pkgconfig-1.2 | `feature`: 'tcl::pkgconfig' | code 1/0,2: invalid command name "::tcl::pkgconfig" \| want: 0 |
| pkgconfig-1.3 | `feature`: 'tcl::pkgconfig' | code 1/0,2: invalid command name "::tcl::pkgconfig" \| want: 0 |
| pkgconfig-2.0 | `feature`: 'tcl::pkgconfig' | code 0/0,2: invalid command name "::tcl::pkgconfig" \| want: wrong # args: should be ":... |
| pkgconfig-2.1 | `feature`: 'tcl::pkgconfig' | code 0/0,2: invalid command name "::tcl::pkgconfig" \| want: bad subcommand "foo": must... |
| pkgconfig-2.2 | `feature`: 'tcl::pkgconfig' | code 0/0,2: invalid command name "::tcl::pkgconfig" \| want: wrong # args: should be ":... |
| pkgconfig-2.3 | `feature`: 'tcl::pkgconfig' | code 0/0,2: invalid command name "::tcl::pkgconfig" \| want: wrong # args: should be ":... |
| pkgconfig-2.4 | `feature`: 'tcl::pkgconfig' | code 0/0,2: invalid command name "::tcl::pkgconfig" \| want: key not known |
| pkgconfig-2.5 | `feature`: 'tcl::pkgconfig' | code 0/0,2: invalid command name "::tcl::pkgconfig" \| want: wrong # args: should be ":... |

### coroutine.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testnrelevels | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### dcall.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testdcall | 6 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### dict.test

| Test | Bucket | Result (start) |
|---|---|---|
| dict-20.21 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: a b c d \| want:  a b c d  |
| dict-20.22 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: a b c d \| want:  a b c d  |
| dict-22.10 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: key "b" not known in dictionary \| want: 0 {} |
| dict-23.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1682 \| want: 5 |
| dict-23.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1713 \| want: 5 |
| dict-24.20.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1916 \| want: 5 |
| dict-24.21 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1943 \| want: 5 |

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 2 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### dstring.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testdstring | 44 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### encoding.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testencoding | 13 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| ucs2 | 2 | `platform`: a constraint of another platform or word size |
| testbytestring | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testgetdefenc | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| teststringbytes | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### env.test

| Test | Bucket | Result (start) |
|---|---|---|
| env-1.1 | `design`: the suite runs without the 'env' capability, so 'env' is ... | code 1/0,2: can't read "env(test)": no such element in array \| want: garbage |
| env-1.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| env-2.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want:  |
| env-2.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: NAME1=t... |
| env-2.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: NAME1=t... |
| env-2.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: NAME1=t... |
| env-3.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: NAME1=t... |
| env-4.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: NAME1=t... |
| env-4.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: \u00a7=... |
| env-4.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: \u00a7=... |
| env-4.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: HOME=/tmp/ztcl-suite-13223/28 PWD=/tmp/ztcl-suite-13223/28 \| want: \u00b6=... |
| env-5.3 | `design`: the suite runs without the 'env' capability, so 'env' is ... | code 1/0,2: can't read "env(THIS_SHOULD_EXIST)": no such element in array \| want: a 1 |
| env-5.4 | `design`: the suite runs without the 'env' capability, so 'env' is ... | code 1/0,2: can't read "env(THIS_SHOULD_EXIST)": no such element in array \| want: 1 a 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 4 | `platform`: a constraint of another platform or word size |

### error.test

| Test | Bucket | Result (start) |
|---|---|---|
| error-19.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: wrong # args to on clause: must be "... on code variableList script" \| wan... |
| error-4.8 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: INNER foo CALL goo UP 1 \| want: INNER {error bar} CALL goo UP 1 |
| error-7.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: namespace \| want: *BadProc* |

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 8 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### event.test

| Test | Bucket | Result (start) |
|---|---|---|
| event-7.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: hello     while executing "error hello"     ("after" script) \| want: hello  ... |
| event-7.7 | `bug`: the result differs from tclsh 8.6.16 | code 2/0,2: foo baz soom     (procedure "bgerror" line 1)     invoked from within "bger... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testfilehandler | 22 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testexithandler | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfilewait | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### exec.test

| Test | Bucket | Result (start) |
|---|---|---|
| exec-11.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: foo |
| exec-18.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: cat: '/foo[{blah': No such file or directory \| want: contents |
| exec-6.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: second msg \| want: second msg foo bar |

| Skipped by | Tests | Bucket |
|---|---|---|
| win | 5 | `platform`: a constraint of another platform or word size |
| nonPortable | 4 | `tcl`: tclsh skips it too |

### execute.test

| Test | Bucket | Result (start) |
|---|---|---|
| execute-6.11 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "load" \| want: {This is a result: 1} {This is a resul... |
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
| expr-old-37.20 | `bug`: 'expr': the result differs | code 1/0,2: expected floating-point number but got "10000000000000000000000000000000000... |
| expr-old-37.22 | `bug`: 'expr': the result differs | code 1/0,2: expected floating-point number but got "17976931348623157000000000000000000... |
| expr-old-37.24 | `bug`: 'expr': the result differs | code 1/0,2: expected floating-point number but got "17976931348623165000000000000000000... |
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
| expr-39.1 | `bug`: 'expr': the result differs | code 0/0,2: 5 \| want: This is a result: 5 |
| expr-39.14 | `bug`: 'expr': the result differs | code 0/0,2: -2147483648 \| want: This is a result: -2147483648 |
| expr-39.17 | `bug`: 'expr': the result differs | code 0/0,2: 5.0 \| want: This is a result: 5.0 |
| expr-39.19 | `bug`: 'expr': the result differs | code 0/0,2: 1e+17 \| want: This is a result: 1e+17 |
| expr-39.2 | `bug`: 'expr': the result differs | code 0/0,2: 3 \| want: This is a result: 3 |
| expr-39.20 | `bug`: 'expr': the result differs | code 1/0,2: expected floating-point number but got "10000000000000000000000000000000000... |
| expr-39.21 | `bug`: 'expr': the result differs | code 0/0,2: 1.7976931348623157e+308 \| want: This is a result: 1.7976931348623157e+308 |
| expr-39.22 | `bug`: 'expr': the result differs | code 1/0,2: expected floating-point number but got "17976931348623157000000000000000000... |
| expr-39.23 | `bug`: 'expr': the result differs | code 0/0,2: Inf \| want: This is a result: Inf |
| expr-39.24 | `bug`: 'expr': the result differs | code 1/0,2: expected floating-point number but got "17976931348623165000000000000000000... |
| expr-39.4 | `bug`: 'expr': the result differs | code 0/0,2: 3 \| want: This is a result: 3 |
| expr-39.8 | `bug`: 'expr': the result differs | code 0/0,2: -2147483648 \| want: This is a result: -2147483648 |
| expr-52.1 | `bug`: 'expr': the result differs | code 1/0,2: invalid command name "::tcl::unsupported::representation" \| want: 0 0 1 1 |

| Skipped by | Tests | Bucket |
|---|---|---|
| longIs32bit | 18 | `platform`: a constraint of another platform or word size |
| testmathfunctions | 11 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| expr:!ieeeFloatingPoint | 5 | `platform`: needs a machine without IEEE floats |

### fCmd.test

| Test | Bucket | Result (start) |
|---|---|---|
| fCmd-12.8 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| fCmd-14.8 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| fCmd-16.9 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| fCmd-17.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| fCmd-18.12 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfa2": links are not available in the root folde... |
| fCmd-18.13 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfa2": links are not available in the root folde... |
| fCmd-18.14 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "/tfa2/b alias": links are not available in the r... |
| fCmd-18.15 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-18.16 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tfalink": links are not available in the root fo... |
| fCmd-19.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| fCmd-20.1 | `bug`: the setup or the cleanup of the test fails | cleanup: could not set permissions for file "tfa/a": no such file or directory |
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
| fCmd-4.14 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: can't create directory "foo/tf1": permission denied |
| fCmd-5.7 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: couldn't open "~/tf1": no such file or directory \| want:  |
| fCmd-6.24 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: error copying "~/td1": permission denied |
| fCmd-6.25 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: error copying "td2" to "~/td1/td2": permission denied |
| fCmd-6.26 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: error copying "~/td1" to "td1": "/root/td1/td2": permission denied |
| fCmd-6.30 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: *: permission denied |
| fCmd-8.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: user "root" doesn't exist \| want: 0 |
| fCmd-9.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: error renaming "td1" to "td2/td1": permission denied |

| Skipped by | Tests | Bucket |
|---|---|---|
| (file stopped early, status 0) | 1 | `design`: the suite runs without the 'env' capability, so 'env(HOME)' is not set |
| testchmod | 19 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 11 | `platform`: a constraint of another platform or word size |
| xdev | 6 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| dontCopyLinks | 3 | `design`: 'file link' is outside the root folder model of the file capability |
| notNetworkFilesystem | 3 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| emptyTest | 2 | `tcl`: tclsh skips it too |
| nonPortable | 1 | `tcl`: tclsh skips it too |
| testsetplatform | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| winLessThan10 | 1 | `platform`: a constraint of another platform or word size |

### fileName.test

| Test | Bucket | Result (start) |
|---|---|---|
| filename-11.13 | `bug`: file names and 'glob': the result differs | code 1/0,2: no files matched glob pattern "~" \| want: /root |
| filename-11.17.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.3 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.4 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.7 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.17.8 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "link": links are not available in the root folde... |
| filename-11.18 | `bug`: file names and 'glob': the result differs | code 0/0,2: globTest/a1 globTest/a2 globTest/a3 globTest/nonexistent {globTest/weird na... |
| filename-11.19 | `bug`: file names and 'glob': the result differs | code 0/0,2: globTest/a1 globTest/a2 globTest/a3 globTest/nonexistent {globTest/weird na... |
| filename-11.20 | `bug`: file names and 'glob': the result differs | code 0/0,2: globTest/a1 globTest/a2 globTest/a3 globTest/nonexistent \| want: globTest/... |
| filename-11.22 | `bug`: file names and 'glob': the result differs | code 0/0,2: glob\[\{Test/a1 glob\[\{Test/a2 glob\[\{Test/a3 glob\[\{Test/nonexistent gl... |
| filename-11.23 | `bug`: file names and 'glob': the result differs | code 0/0,2: glob\[\{Test/a1 glob\[\{Test/a2 glob\[\{Test/a3 glob\[\{Test/nonexistent gl... |
| filename-11.24 | `bug`: file names and 'glob': the result differs | code 0/0,2: glob\[\{Test/a1 glob\[\{Test/a2 glob\[\{Test/a3 glob\[\{Test/nonexistent gl... |
| filename-11.25 | `bug`: file names and 'glob': the result differs | code 0/0,2: glob\[\{Test/a1 glob\[\{Test/a2 glob\[\{Test/a3 glob\[\{Test/nonexistent \|... |
| filename-11.25.1 | `bug`: file names and 'glob': the result differs | code 0/0,2: glob\[\{Test/a1 glob\[\{Test/a2 glob\[\{Test/a3 glob\[\{Test/nonexistent \|... |
| filename-11.25.2 | `bug`: file names and 'glob': the result differs | code 0/0,2: glob\[\{Test/a1 glob\[\{Test/a2 glob\[\{Test/a3 glob\[\{Test/nonexistent \|... |
| filename-14.15 | `bug`: file names and 'glob': the result differs | code 0/0,2: globTest/a1/ globTest/a2/ globTest/a3/ globTest/nonexistent/ \| want: globT... |
| filename-14.7 | `bug`: file names and 'glob': the result differs | code 0/0,2: globTest/a1 globTest/a2 globTest/a3 globTest/nonexistent {globTest/weird na... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testsetplatform | 133 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| win | 37 | `platform`: a constraint of another platform or word size |
| nonPortable | 7 | `tcl`: tclsh skips it too |
| testtranslatefilename | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### fileSystem.test

| Test | Bucket | Result (start) |
|---|---|---|
| filesystem-1.30.3 | `bug`: file names and 'glob': the result differs | code 0/0,2: 1 0 \| want: 1 1 |
| filesystem-1.45 | `bug`: file names and 'glob': the result differs | code 1/0,2: couldn't access "/xxx/../../bar": permission denied \| want: ok |
| filesystem-1.47 | `bug`: file names and 'glob': the result differs | code 1/0,2: couldn't access "/..": permission denied \| want: ok |
| filesystem-1.48 | `bug`: file names and 'glob': the result differs | code 1/0,2: couldn't access "/../": permission denied \| want: ok |
| filesystem-1.51 | `bug`: file names and 'glob': the result differs | code 1/0,2: couldn't access "/../..": permission denied \| want: ok |
| filesystem-1.51.1 | `bug`: file names and 'glob': the result differs | code 1/0,2: couldn't access "/../../": permission denied \| want: ok |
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
| format-19.4.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:                                                                              ... |
| format-20.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "tcl::unsupported::representation" \| want: value is a... |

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
| history-10.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "::tcl::unsupported::representation" \| want: 1 2 1 |
| history-10.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "::tcl::unsupported::representation" \| want: 1 2 1 |

### http.test

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |
| nonPortable | 1 | `tcl`: tclsh skips it too |

### http11.test

| Test | Bucket | Result (start) |
|---|---|---|
| http11-1.0 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.1 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.10 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.11 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.12 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.13 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.2 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.3 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.4 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.5 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.6 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.7 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.8 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-1.9 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.0 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.1 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.10 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.11 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.12 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.2 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.3 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.4 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.4.1 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.5 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.6 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.7 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.8 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-2.9 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.0 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.1 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.2 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.3 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.4 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.5 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.6 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.7 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.8 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-3.9 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-4.0 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-4.1 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-4.2 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |
| http11-4.3 | `feature`: the 'http' package | setup: can't wait for variable "httpd_output": would wait forever |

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

| Skipped by | Tests | Bucket |
|---|---|---|
| testindexobj | 33 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testparseargs | 12 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### info.test

| Test | Bucket | Result (start) |
|---|---|---|
| info-3.1 | `bug`: 'info': the result differs | code 0/0,2: 3 \| want: 4 |
| info-3.2 | `bug`: 'info': the result differs | code 0/0,2: 3 \| want: 4 |
| info-3.3 | `bug`: 'info': the result differs | code 0/0,2: 3 \| want: 4 |
| info-30.13 | `bug`: 'info': the result differs | code 0/0,2: type eval line 3 cmd {info frame 0} level 0 \| want: type source line 1550 ... |
| info-30.14 | `bug`: 'info': the result differs | code 0/0,2:  type eval line 2 cmd {info frame 0} proc ::abra \| want:  type source line... |
| info-30.15 | `bug`: 'info': the result differs | code 0/0,2: type source line 1572 file info.test cmd {info frame 0} proc ::b level 0 \|... |
| info-30.18 | `bug`: 'info': the result differs | code 0/0,2:  type eval line 2 cmd {info frame 0} proc ::abra \| want:  type eval line 3... |
| info-30.19 | `bug`: 'info': the result differs | code 0/0,2:  type source line 1621 file info.test cmd {info frame 0} proc ::a level 0 t... |
| info-30.20 | `bug`: 'info': the result differs | code 0/0,2: type source line 1639 file info.test cmd {info frame 0} proc ::tcltest::Run... |
| info-30.26 | `bug`: 'info': the result differs | code 0/0,2: type source line 1714 file info.test cmd {info frame 0} proc ::tcltest::Run... |
| info-30.46 | `bug`: 'info': the result differs | code 1/0,2: can't read "a(1)": no such element in array \| want: YES |
| info-30.47 | `bug`: 'info': the result differs | code 1/0,2: can't read "a( 2)": no such element in array \| want: YES |
| info-33.10 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.2 | `bug`: 'info': the result differs | code 0/0,2: type proc line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.23 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.24 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.25 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.26 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.28 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.29 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.3 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.30 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.31 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.6 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-33.7 | `bug`: 'info': the result differs | code 0/0,2: type eval line 1 cmd {info frame 0} proc ::foo::bar level 0 \| want: type s... |
| info-38.2 | `bug`: 'info': the result differs | code 0/0,2: 3 {type proc line 5 cmd {info frame $level} proc ::etrace level 0} 2 {type ... |
| info-38.4 | `bug`: 'info': the result differs | code 0/0,2: 4 {type proc line 5 cmd {info frame $level} proc ::etrace level 0} 3 {type ... |
| info-38.6 | `bug`: 'info': the result differs | code 0/0,2: 5 {type proc line 5 cmd {info frame $level} proc ::etrace level 0} 4 {type ... |
| info-38.7 | `bug`: 'info': the result differs | code 0/0,2: 9 {type source line 730 file info.test cmd {info frame $level} proc ::etrac... |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 3 | `tcl`: tclsh skips it too |

### init.test

| Test | Bucket | Result (start) |
|---|---|---|
| init-0.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 0 0 \| want: 1 0 1 |
| init-2.8 | `bug`: the setup or the cleanup of the test fails | cleanup: can't delete "tcl::HistAdd": command doesn't exist |
| init-5.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 xxx {-code 1 -level 0 -errorstack {INNER ::xxx UP 1} -errorcode NONE -err... |

### interp.test

| Test | Bucket | Result (start) |
|---|---|---|
| interp-1.2 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "frobox": must be alias, aliases, bgerror, cancel, children, creat... |
| interp-1.7 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "hello": must be alias, aliases, bgerror, cancel, children, create... |
| interp-1.8 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "-froboz": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-1.9 | `message`: an error where tclsh also gives one, with another message | code 1/1: bad option "-froboz": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-15.1 | `bug`: the standard channels are not in the channel table | code 1/0,2: can not find channel named "stdout" \| want: 1 {can not find channel named ... |
| interp-15.2 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-15.3 | `bug`: the standard channels are not in the channel table | code 0/0,2: 0 {} \| want: 1 {can not find channel named "stdout"} |
| interp-15.4 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-15.5 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-15.6 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| interp-15.7 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "transfer": must be alias, aliases, bgerror, cancel, children, c... |
| interp-15.8 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "transfer": must be alias, aliases, bgerror, cancel, children, c... |
| interp-19.6 | `bug`: 'interp': the result differs | code 0/0,2: foo ::foo \| want: ::foo foo |
| interp-20.23 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} \| want: 1 {permission denied: safe inter... |
| interp-20.24 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} \| want: 1 {permission denied: safe inter... |
| interp-20.28 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 0 {} 1 {invalid command name "interp"} \| want: 0 {} 1 {permission denied: ... |
| interp-20.29 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 0 {} 1 {invalid command name "interp"} \| want: 0 {} 1 {permission denied: ... |
| interp-20.30 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 0 {} 1 {invalid command name "interp"} \| want: 0 {} 1 {permission denied: ... |
| interp-20.32 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} \| want: 1 {not allowed to invoke hidden ... |
| interp-20.33 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} 0 {a b c} \| want: 1 {not allowed to invo... |
| interp-20.34 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} 0 {a b c} \| want: 1 {not allowed to invo... |
| interp-20.49 | `bug`: 'interp': the result differs | code 1/0,2: invalid hidden command name "source" \| want: ::foo |
| interp-20.50.1 | `bug`: 'interp': the result differs | code 0/0: wrong # args: should be "coroutine name cmd ?arg ...?"     invoked from withi... |
| interp-21.5 | `bug`: 'interp': the result differs | code 0/0,2:  \| want: cd encoding exec exit fconfigure file glob load open pwd socket s... |
| interp-21.8 | `bug`: 'interp': the result differs | code 0/0,2:  \| want: cd encoding exec exit fconfigure file glob load open pwd socket s... |
| interp-22.5 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: invalid command name "interp" \| want: permission denied: safe interpreter ... |
| interp-23.2 | `bug`: 'interp': the result differs | code 0/0,2: {} bar {} bar bar {} {} \| want: {cd encoding exec exit fconfigure file glo... |
| interp-24.10 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} 1 {invalid command name "interp"} \| want... |
| interp-24.12 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} 1 {invalid command name "interp"} \| want... |
| interp-29.2.1 | `bug`: 'interp': the result differs | code 0/0,2: 600 \| want: 1000 |
| interp-29.2.2 | `bug`: 'interp': the result differs | code 0/0,2: 600 \| want: 1000 |
| interp-29.2.3 | `bug`: 'interp': the result differs | code 0/0,2: 600 \| want: 1000 |
| interp-29.3.10b | `bug`: the recursion limit and its message | code 0/0,2: 0 ok \| want: 1 {too many nested evaluations (infinite loop?)} |
| interp-29.3.11b | `bug`: the recursion limit and its message | code 0/0,2: 0 ok \| want: 1 {too many nested evaluations (infinite loop?)} |
| interp-29.3.4 | `bug`: 'interp': the result differs | code 0/0,2: 0 ok \| want: 1 {falling back due to new recursion limit} |
| interp-29.3.5 | `bug`: 'interp': the result differs | code 0/0,2: 0 ok \| want: 1 {falling back due to new recursion limit} |
| interp-29.3.7c | `bug`: the recursion limit and its message | code 0/0,2: 0 ok \| want: 1 {too many nested evaluations (infinite loop?)} |
| interp-29.3.8b | `bug`: the recursion limit and its message | code 0/0,2: 0 ok \| want: 1 {too many nested evaluations (infinite loop?)} |
| interp-29.4.1 | `bug`: 'interp': the result differs | code 0/0,2: 599 \| want: 50 |
| interp-29.4.2 | `bug`: 'interp': the result differs | code 0/0,2: 599 \| want: 50 |
| interp-29.5.1 | `bug`: the recursion limit and its message | code 1/0,2: the recursion limit of this interpreter is 600 \| want: 1 20000 |
| interp-29.5.2 | `bug`: the recursion limit and its message | code 1/0,2: the recursion limit of this interpreter is 600 \| want: 1 20000 |
| interp-29.5.3 | `bug`: the recursion limit and its message | code 1/0,2: the recursion limit of this interpreter is 600 \| want: 1 20000 |
| interp-29.5.4 | `bug`: the recursion limit and its message | code 1/0,2: the recursion limit of this interpreter is 600 \| want: 1 20000 |
| interp-29.6.1 | `bug`: 'interp': the result differs | code 0/0,2: 600 \| want: 1000 |
| interp-29.6.10 | `bug`: safe interpreters: hidden commands and their messages | code 1/0,2: interpreter named "child" already exists, cannot create \| want: 1 {permiss... |
| interp-29.6.2 | `bug`: 'interp': the result differs | code 0/0,2: 600 \| want: 1000 |
| interp-29.6.8 | `bug`: safe interpreters: hidden commands and their messages | code 0/0,2: 1 {invalid command name "interp"} \| want: 1 {permission denied: safe inter... |
| interp-29.6.9 | `bug`: safe interpreters: hidden commands and their messages | code 1/0,2: invalid command name "interp" \| want: 1 {permission denied: safe interpret... |
| interp-34.10 | `bug`: 'interp': the result differs | code 0/0,2: 1 2 {1 2} \| want: 1 {time limit exceeded} |
| interp-34.11 | `bug`: 'interp': the result differs | code 2/0,2: 0 {} ok \| want: cb1 cb2 1 {time limit exceeded} ok |
| interp-34.12 | `bug`: 'interp': the result differs | code 2/0,2: 0 {} ok \| want: cb1 cb1 0 {} ok |
| interp-34.13 | `bug`: 'interp': the result differs | code 0/1: timeout \| want: limit exceeded |
| interp-34.4 | `bug`: 'interp': the result differs | code 0/0,2: 3 7 b \| want: 6 4 b |
| interp-34.5 | `bug`: 'interp': the result differs | code 0/0,2: 3 7 b \| want: 6 4 b |
| interp-34.6 | `bug`: 'interp': the result differs | code 0/0,2: 3 7 b \| want: 6 4 b |
| interp-34.7 | `bug`: 'interp': the result differs | code 1/0,2: attempt to call eval in deleted interpreter \| want: 4 0 |
| interp-34.8 | `message`: an error where tclsh also gives one, with another message | code 1/1: can't wait for variable "x": would wait forever \| want: limit exceeded |
| interp-34.9 | `bug`: 'interp': the result differs | code 0/0,2: 0 {} 10001 \| want: 1 {time limit exceeded} OK |
| interp-36.3 | `bug`: 'interp': the result differs | setup: interpreter named "child" already exists, cannot create |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 7 | `tcl`: tclsh skips it too |
| testinterpdelete | 6 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### io.test

| Test | Bucket | Result (start) |
|---|---|---|
| io-14.2 | `bug`: channels: the result differs | code 0/0,2: {} {} {} \| want: line line none |
| io-14.3 | `bug`: channels: the result differs | code 1/0,2: child process exited abnormally \| want: { out } {err } |
| io-14.4 | `bug`: channels: the result differs | code 1/0,2: child process exited abnormally \| want: { close stdin stdout } {stderr } |
| io-14.5 | `bug`: the standard channels are not in the channel table | code 0/0,2: {can not find channel named "stdin"} {can not find channel named "stdin"} {... |
| io-14.6 | `bug`: the standard channels are not in the channel table | code 0/0,2: {} {can not find channel named "stdout"} {} \| want: {} {} {can not find ch... |
| io-14.7 | `bug`: the standard channels are not in the channel table | code 0/0,2: {} {can not find channel named "stderr"} {} \| want: {} {} {can not find ch... |
| io-20.5 | `bug`: channels: the result differs | code 0/0,2:  \| want: 777 |
| io-28.2 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| io-29.35 | `feature`: the 'interp' subcommands bgerror, cancel, debug, limit, s... | code 1/0,2: bad option "share": must be alias, aliases, bgerror, cancel, children, crea... |
| io-29.36.2 | `bug`: channels: the result differs | code 0/0,2: {<1 line>} {<2 line>} <> {<3 line>} {<1 line>} {<2 line>} {<3 line>} {<1 li... |
| io-52.10 | `bug`: channels: the result differs | code 0/0,2: 3 \| want: 5 |
| io-52.11 | `bug`: channels: the result differs | code 0/0,2: 5 \| want: 3 |
| io-52.7 | `bug`: channels: the result differs | code 0/0,2: 0 0 \| want: 0 0 ok |
| io-53.13 | `message`: an error where tclsh also gives one, with another message | code 1/1: FAIL \| want: error reading "*": * |
| io-53.14 | `bug`: channels: the result differs | code 0/1: 4 \| want: error writing "*": * |
| io-53.15 | `bug`: channels: the result differs | code 0/0,2: 0 \| want: 100 |
| io-53.16 | `bug`: channels: the result differs | code 0/0,2: 0 \| want: 100 |
| io-53.7 | `bug`: channels: the result differs | code 1/0,2: illegal use of & in a command pipeline \| want: 3450 |
| io-61.1 | `bug`: channels: the result differs | code 0/0,2: 77 {} 77 \| want: 77 = 23431 |
| io-75.2 | `bug`: channels: the result differs | code 0/0,2: A" \| want: A? |

| Skipped by | Tests | Bucket |
|---|---|---|
| testchannel | 354 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfevent | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 8 | `tcl`: tclsh skips it too |
| testchannelevent | 7 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| nonPortable | 2 | `tcl`: tclsh skips it too |
| win | 2 | `platform`: a constraint of another platform or word size |
| extensive | 1 | `tcl`: tclsh skips it too |
| makeFileInHome | 1 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| testbytestring | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testmainthread | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### ioCmd.test

| Test | Bucket | Result (start) |
|---|---|---|
| ioCmd-13.11 | `bug`: channels: the result differs | code 2/0,2: 34123456x \| want: 341234x6 |
| iocmd-12.4 | `bug`: channels: the result differs | code 0/0,2: -1 \| want: 0 |
| iocmd-21.22 | `bug`: channels: the result differs | code 0/1: a \| want: *invalid argument* |
| iocmd-24.15 | `bug`: channels: the result differs | code 1/0,2: EAGAIN \| want: {write rc* ABC} {watch rc* write} {} |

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

| Skipped by | Tests | Bucket |
|---|---|---|
| testlink | 29 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### list.test

| Test | Bucket | Result (start) |
|---|---|---|
| list-1.26 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: #\{ #\{ \| want: \#\{ #\{ |

### listObj.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 4 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 1 | `tcl`: tclsh skips it too |

### load.test

| Test | Bucket | Result (start) |
|---|---|---|
| load-1.1 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: wrong # args: should be "load ?-global? ... |
| load-1.2 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: wrong # args: should be "load ?-global? ... |
| load-1.3 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: could not find interpreter "foobar" |
| load-1.4 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: must specify either file name or package... |
| load-1.5 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: must specify either file name or package... |
| load-1.6 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: package "Unknown" isn't loaded statically |
| load-1.7 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: bad option "-abc": must be -global, -laz... |
| load-1.8 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "load" \| want: couldn't figure out package name for -gl... |

| Skipped by | Tests | Bucket |
|---|---|---|
| pkga.soRequired | 12 | `internals`: a C test package of the Tcl build |
| teststaticpkg | 5 | `internals`: a C test command of the Tcl test binary |
| teststaticpkg_8.x | 5 | `internals`: a C test command of the Tcl test binary |

### lrange.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testpurebytesobj | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### lsearch.test

| Test | Bucket | Result (start) |
|---|---|---|
| lsearch-19.7 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 end \| want: 0 1 |
| lsearch-19.8 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: {0 end} \| want: {0 1} |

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

| Test | Bucket | Result (start) |
|---|---|---|
| Tcl_Main-1.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: -script {} 0  \| want: /ztclsh -script 0  |
| Tcl_Main-1.7 | `bug`: the setup or the cleanup of the test fails | cleanup: couldn't read file "-encoding": no such file or directory |
| Tcl_Main-1.8 | `bug`: the setup or the cleanup of the test fails | cleanup: couldn't read file "-encoding": no such file or directory |
| Tcl_Main-1.9 | `bug`: the setup or the cleanup of the test fails | cleanup: couldn't read file "-enc": no such file or directory |
| Tcl_Main-3.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {child process exited abnormally} {ERROR } \| want: 1 {child process exit... |
| Tcl_Main-3.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 child process exited abnormally missing close-brace  \| want: 1 child pro... |
| Tcl_Main-5.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: can't set "tcl_interactive": variable must have boolean value  |
| Tcl_Main-5.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 {} \| want: 0 SUCCESS |
| Tcl_Main-6.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: 1 %  |
| Tcl_Main-6.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: not reached  \| want: 1  |
| Tcl_Main-6.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: YES  \| want: 1 % YES  |
| Tcl_Main-6.6 | `bug`: the setup or the cleanup of the test fails | cleanup: can not find channel named "file45" |
| Tcl_Main-6.7 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: invalid command name "foo"  \| want: 1 % %  |
| Tcl_Main-9.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: This is   a test  \| want: 1 one two This is   a test one  |
| Tcl_Main-9.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: can't read "errorInfo": no such variable  \| want: 1 foo % foo     while ex... |
| Tcl_Main-9.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: 1 %  |
| Tcl_Main-9.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: 1 foo  |

| Skipped by | Tests | Bucket |
|---|---|---|
| Tcltest | 36 | `internals`: a C test command or package of the Tcl test binary |

### mathop.test

| Test | Bucket | Result (start) |
|---|---|---|
| mathop-25.30 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |

### misc.test

| Test | Bucket | Result (start) |
|---|---|---|
| misc-1.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 missing close-brace for variable name missing close-brace for variable na... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testhashsystemhash | 299 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### msgcat.test

| Test | Bucket | Result (start) |
|---|---|---|
| msgcat-0.0 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.1 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.2 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.3 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.4 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.5 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.6 | `feature`: the 'msgcat' package | setup: invalid command name "i" |
| msgcat-0.7 | `feature`: the 'msgcat' package | setup: invalid command name "i" |

### namespace.test

| Test | Bucket | Result (start) |
|---|---|---|
| namespace-10.5 | `bug`: namespaces: the result differs | code 0/1:  \| want: * |
| namespace-17.7 | `bug`: namespaces: the result differs | code 1/0,2: can't read "x": no such variable \| want: 314159 |
| namespace-42.10 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "::two" \| want: invalid command name *three* |
| namespace-46.8 | `bug`: namespaces: the result differs | code 0/0,2: 0 0 \| want: 1 0 |
| namespace-51.14 | `bug`: namespaces: the result differs | code 0/0,2: foo0 foo0 {foo0 foo2} foo0 foo0 \| want: foo0 {foo1 foo2 foo0} {foo2 foo1 f... |
| namespace-52.11 | `bug`: namespaces: the result differs | code 0/0,2: FAIL \| want: SUCCESS |
| namespace-55.2 | `design`: inspects the bytecode of Tcl; ztcl has its own bytecode | code 1/0,2: invalid command name "::tcl::unsupported::disassemble" \| want: 1 1 1 * |
| namespace-56.6 | `bug`: namespaces: the result differs | code 2/0,2: 0 \| want: 2 |
| namespace-7.7 | `bug`: namespaces: the result differs | code 1/0,2: invalid command name "infocommands" \| want:  |
| namespace-9.9 | `bug`: namespaces: the result differs | code 0/1: ::one::cmd \| want: import pattern * would create a loop* |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testevalobjv | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### notify.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testevent | 23 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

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
| package-13.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: stable \| want: latest |
| package-3.26 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {ifneeded test} {EI     ("foreach" body line 3)     invoked from within "... |

### parse.test

| Test | Bucket | Result (start) |
|---|---|---|
| parse-18.19 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 abc, \| want: 1 {extra characters after close-brace} |
| parse-19.1 | `bug`: the setup or the cleanup of the test fails | setup: invalid command name "load" |
| parse-19.2 | `bug`: the setup or the cleanup of the test fails | setup: invalid command name "load" |
| parse-8.12 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: ns \| want: global |
| parse-9.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {can't read "x": no such variable     while executing "set x"} \| want: 1... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testparser | 117 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testparsevarname | 12 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testevalobjv | 10 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testparsevar | 5 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testbytestring | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 2 | `tcl`: tclsh skips it too |
| testevent | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### parseExpr.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testexprparser | 215 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| expr:testexprparser && !ieeeFloatingPoint | 1 | `internals`: a C test command or package of the Tcl test binary |
| expr:testexprparser && ieeeFloatingPoint | 1 | `internals`: a C test command or package of the Tcl test binary |

### parseOld.test

| Test | Bucket | Result (start) |
|---|---|---|
| parseOld-10.14 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 {missing )} {missing )     while executing "eval \$x[format "%01000d" 0](... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testbytestring | 3 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### pkgMkIndex.test

| Skipped by | Tests | Bucket |
|---|---|---|
| pkga.soRequired | 2 | `internals`: a C test package of the Tcl build |

### platform.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testCPUID | 1 | `internals`: a C test command or package of the Tcl test binary |

### proc-old.test

| Test | Bucket | Result (start) |
|---|---|---|
| proc-old-5.14 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: invoked "break" outside of a loop     while executing "tproc" \| want: invo... |
| proc-old-5.15 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: invoked "continue" outside of a loop     while executing "tproc" \| want: i... |
| proc-old-7.11 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "normalizeMsg" \| want: 1 {couldn't open "_bad_file_na... |
| proc-old-7.12 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "normalizeMsg" \| want: 1 {couldn't open "_bad_file_na... |
| proc-old-7.13 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "normalizeMsg" \| want: 1 {couldn't open "_bad_file_na... |
| proc-old-7.14 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "normalizeMsg" \| want: 1 {couldn't open "_bad_file_na... |

### proc.test

| Skipped by | Tests | Bucket |
|---|---|---|
| procbodytest | 9 | `internals`: a C test command or package of the Tcl test binary |

### reg.test

| Test | Bucket | Result (start) |
|---|---|---|
| reg-11.1 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.1 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.2 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.2 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.3 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: REG_UNONPOSIX \| want: {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.3 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: REG_UNONPOSIX \| want: {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.4 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.4 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.5 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.5 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.6 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: REG_UNONPOSIX \| want: {REG_UNONPOSIX REG_ULOCALE} |
| reg-11.6 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: REG_UNONPOSIX \| want: {REG_UNONPOSIX REG_ULOCALE} |
| reg-13.33.execute | `bug`: regular expressions: the match differs | code 0/0,2: 0 {} \| want: 1 aï¿½0x |
| reg-13.34.execute | `bug`: regular expressions: the match differs | code 0/0,2: 0 {} \| want: 1 aï¿½0x |
| reg-13.6.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-16.3.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {} |
| reg-17.1.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UNONPOSIX |
| reg-19.4 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-19.4 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-19.5 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: {} \| want: REG_UUNPORT |
| reg-19.5 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: {} \| want: REG_UUNPORT |
| reg-2.1.error | `bug`: regular expressions: the error class of a bad pattern | code 0/0,2: 0 REG_BADRPT \| want: 1 REG_INVARG |
| reg-2.2.error | `bug`: regular expressions: the error class of a bad pattern | code 0/0,2: 0 REG_BADRPT \| want: 1 REG_INVARG |
| reg-2.3.error | `bug`: regular expressions: the error class of a bad pattern | code 0/0,2: 0 REG_BADRPT \| want: 1 REG_INVARG |
| reg-2.4.error | `bug`: regular expressions: the error class of a bad pattern | code 0/0,2: 0 REG_BADRPT \| want: 1 REG_INVARG |
| reg-2.5.error | `bug`: regular expressions: the error class of a bad pattern | code 0/0,2: 0 REG_BADRPT \| want: 1 REG_INVARG |
| reg-21.35.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 3 {} \| want: 3 REG_UUNPORT |
| reg-21.35.execute | `bug`: regular expressions: the match differs | code 0/0,2: 1 { TO foo} foo foo {} \| want: 1 { TO foo} foo o {} |
| reg-29.1.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {3 2} {} |
| reg-29.10.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {7 6} |
| reg-29.11.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {2 3} {} |
| reg-29.12.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {5 4} |
| reg-29.13.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {6 5} |
| reg-29.14.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {6 5} |
| reg-29.15.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {7 6} |
| reg-29.16.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {3 4} {2 4} |
| reg-29.17.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {3 5} {} |
| reg-29.2.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {1 2} {} |
| reg-29.3.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {0 3} {} |
| reg-29.4.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {3 4} {} |
| reg-29.5.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {0 2} {0 2} |
| reg-29.6.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {2 4} |
| reg-29.7.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 0 {2 3} {} |
| reg-29.8.execute | `internals`: a C test command of the Tcl test binary, with no stand-in... | code 1/0,2: testregexp: REG_EXPECT has no stand-in \| want: 1 {2 4} {2 4} |
| reg-30.6 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-30.6 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-30.8.execute | `bug`: regular expressions: the match differs | code 0/0,2: 1 \| want: 0 |
| reg-32.1 | `bug`: regular expressions: the match differs | code 1/0,2: can't read "resvar": no such variable \| want: 0 7 |
| reg-32.2 | `bug`: regular expressions: the match differs | code 1/0,2: can't read "resvar": no such variable \| want: 0 7 |
| reg-32.3 | `bug`: regular expressions: the match differs | code 1/0,2: can't read "resvar": no such variable \| want: 0 7 |
| reg-32.3.1 | `bug`: regular expressions: the match differs | code 1/0,2: can't read "resvar": no such variable \| want: 0 -1 |
| reg-9.11 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_ULOCALE |
| reg-9.11 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_ULOCALE |
| reg-9.13 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: {} \| want: REG_ULOCALE |
| reg-9.13 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: {} \| want: REG_ULOCALE |
| reg-9.15 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-9.15 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-9.16 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-9.16 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 REG_UNONPOSIX \| want: 0 {REG_UNONPOSIX REG_ULOCALE} |
| reg-9.27 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.27 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.29 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.29 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.32 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.32 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.4 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_ULOCALE |
| reg-9.4 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_ULOCALE |
| reg-9.44.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {REG_UBBS REG_UNONPOSIX} \| want: 0 {REG_UBBS REG_UNONPOSIX REG_UUNPORT} |
| reg-9.5 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 {REG_UUNPORT REG_ULOCALE} |
| reg-9.5 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 {REG_UUNPORT REG_ULOCALE} |
| reg-9.6 ARE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |
| reg-9.6 BRE.compile | `feature`: the REG_U flags of 'regexp -about' | code 0/0,2: 0 {} \| want: 0 REG_UUNPORT |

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

| Test | Bucket | Result (start) |
|---|---|---|
| rename-5.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "tcl_wordBreakBefore" \| want:  |

| Skipped by | Tests | Bucket |
|---|---|---|
| testdel | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### resolver.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testinterpresolver | 10 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### result.test

| Test | Bucket | Result (start) |
|---|---|---|
| result-6.3 | `internals`: the C API of Tcl | code 0/0,2: eek \| want: bad -errorcode value: expected a list but got "{}a" |
| result-6.4 | `internals`: the C API of Tcl | code 0/0,2: {list element in braces followed by "a" instead of space} {TCL VALUE LIST J... |
| result-6.5 | `internals`: the C API of Tcl | code 0/0,2: eek NONE a \| want: {forbidden odd-sized list for -errorstack: "a"} {TCL RE... |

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
| safe-11.1a | `feature`: the 'safe' package | code 1/1: unknown or ambiguous subcommand "foobar": must be convertfrom, convertto, dir... |
| safe-11.7.1 | `feature`: the 'safe' package | code 0/0: wrong # args: should be "encoding convertfrom ?encoding? data"     invoked fr... |
| safe-11.8.1 | `feature`: the 'safe' package | code 0/0: wrong # args: should be "encoding convertto ?encoding? data"     invoked from... |
| safe-14.1 | `feature`: a library package of Tcl: safe, msgcat, http, the package... | code 1/0,2: invalid command name "::tcl::tm::path" \| want:  |
| safe-15.1 | `feature`: the 'safe' package | code 1/0,2: invalid command name "tcl::file::split" \| want: 1 {a b c} 1 {a b c} 1 {inv... |
| safe-15.2 | `feature`: the 'safe' package | code 1/0,2: invalid command name "tcl::file::split" \| want: 1 {a b c} 1 {a b c} 1 {inv... |
| safe-16.2 | `feature`: the 'safe' package | code 0/0,2: ./~ \| want: ./~USER |
| safe-16.7 | `feature`: the 'safe' package | code 0/0,2: ~ \| want: ~USER |
| safe-16.8 | `feature`: the 'safe' package | code 0/0,2: ~ \| want: ~USER |
| safe-2.3 | `feature`: the 'safe' package | code 0/0,2:  \| want: ::tcl::mathfunc::max ::tcl::mathfunc::min clock |
| safe-3.3 | `feature`: the 'safe' package | code 1/0,2: no such file or directory \| want:  |
| safe-3.4 | `feature`: the 'safe' package | code 1/0,2: no such file or directory \| want:  |
| safe-5.1 | `feature`: the 'safe' package | code 0/0,2: 1 {invalid command name "report1"} 1 {invalid command name "report2"} \| wa... |
| safe-5.3 | `feature`: the 'safe' package | code 0/0,2: 1 {can't find package SafeTestPackage1} 1 {can't find package SafeTestPacka... |
| safe-5.4 | `feature`: the 'safe' package | code 0/0,2: 1 {can't find package SafeTestPackage1} 1 {can't find package SafeTestPacka... |
| safe-5.5 | `feature`: the 'safe' package | code 1/0,2: invalid command name "test0::try0" \| want: 0 0.5 0 1.0 0 2.0 -- res0 res1 ... |
| safe-5.6 | `feature`: the 'safe' package | code 1/0,2: invalid command name "test0::try0" \| want: 0 0.5 0 1.0 0 2.0 -- res0 res1 ... |
| safe-6.1 | `feature`: the 'safe' package | code 0/0,2: tcl_interactive tcl_patchLevel tcl_platform tcl_precision tcl_version \| wa... |
| safe-7.1 | `feature`: the 'safe' package | code 1/0,2: can't find package SafeTestPackage1 \| want: 1.2.3 |
| safe-7.2 | `feature`: the 'safe' package | code 0/0,2: {$p(:0:)} {$p(:1:)} {$p(:2:)} -- 1 {can't find package SafeTestPackage1} --... |
| safe-7.4 | `feature`: the 'safe' package | code 0/0,2: {$p(:0:)} {$p(:1:)} -- 1 {can't find package SafeTestPackage1} -- {TCLLIB T... |
| safe-8.10 | `feature`: the 'safe' package | code 1/0,2: boom \| want: ok |
| safe-9.10 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- {$p(:2:)} {$p(:1:)} -- 1 {invalid command name "repo... |
| safe-9.11 | `feature`: the 'safe' package | code 0/0,2: {$p(:2:)} {$p(:3:)} -- {$p(:3:)} {$p(:2:)} -- 1 {can't find package SafeTes... |
| safe-9.12 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- {$p(:2:)} {$p(:1:)} -- 1 {can't find package SafeTes... |
| safe-9.13 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- 1 {/auto0/auto1 not found in access path} -- 1 {/aut... |
| safe-9.20 | `feature`: a library package of Tcl: safe, msgcat, http, the package... | code 1/0,2: invalid command name "tcl::tm::path" \| want: {{$p(:1:)} {$p(:2:)} {$p(:3:)... |
| safe-9.21 | `feature`: a library package of Tcl: safe, msgcat, http, the package... | code 1/0,2: invalid command name "tcl::tm::path" \| want: {{$p(:1:)} {$p(:2:)} {$p(:3:)... |
| safe-9.22 | `feature`: a library package of Tcl: safe, msgcat, http, the package... | code 1/0,2: invalid command name "tcl::tm::path" \| want: {{$p(:1:)} {$p(:2:)} {$p(:3:)... |
| safe-9.23 | `feature`: a library package of Tcl: safe, msgcat, http, the package... | code 1/0,2: invalid command name "tcl::tm::path" \| want: {{$p(:1:)} {$p(:2:)} {$p(:3:)... |
| safe-9.24 | `feature`: a library package of Tcl: safe, msgcat, http, the package... | code 1/0,2: invalid command name "tcl::tm::path" \| want: {{$p(:1:)} {$p(:2:)} {$p(:3:)... |
| safe-9.8 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- 1 {invalid command name "report1"} 1 {invalid comman... |
| safe-9.9 | `feature`: the 'safe' package | code 0/0,2: {$p(:1:)} {$p(:2:)} -- {$p(:2:)} {$p(:1:)} -- 1 {invalid command name "repo... |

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
| set-old-9.10 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 a 0 a \| want: 1 {couldn't find search "s-1-a"} 1 {couldn't find search "... |

### set.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testset2 | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### socket.test

| Test | Bucket | Result (start) |
|---|---|---|
| socket-14.11.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: socket is not connected |
| socket-14.5 | `message`: an error where tclsh also gives one, with another message | code 1/1: couldn't open socket: the network policy does not allow the address "192.0.2.... |
| socket-14.8.0 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: ok |
| socket-14.8.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: {} {connection refused} {} \| want: {error reading "sock*": socket is not c... |
| socket_inet-5.1 | `bug`: the result differs from tclsh 8.6.16 | code 2/0,2: htons problem, should be disallowed, are you running as SU? \| want: couldn... |
| socket_inet-5.3 | `bug`: the result differs from tclsh 8.6.16 | code 2/0,2: htons problem, should be disallowed, are you running as SU? \| want: couldn... |

| Skipped by | Tests | Bucket |
|---|---|---|
| supported_inet6 | 12 | `platform`: the host of the run has no IPv6 |
| localhost_v6 | 2 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| nonPortable | 1 | `tcl`: tclsh skips it too |
| win | 1 | `platform`: a constraint of another platform or word size |

### split.test

| Test | Bucket | Result (start) |
|---|---|---|
| split-1.15 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: a ï¿½ \| want: a ð© b |

### stack.test

| Test | Bucket | Result (start) |
|---|---|---|
| stack-2.1 | `bug`: the recursion limit and its message | code 0/0,2: invalid command name "notaknownproc" \| want: too many nested evaluations (... |
| stack-3.1 | `bug`: the recursion limit and its message | code 1/0,2: 1 1 the recursion limit of this interpreter is 600 \| want: 1 1 |

### string.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testbytestring | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 6 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testindexobj | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| utf16 | 2 | `design`: ztcl strings hold full code points, as in Tcl 9; Tcl 8.6 uses UTF-16 surrogates |

### stringComp.test

| Skipped by | Tests | Bucket |
|---|---|---|
| memory | 1 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |

### stringObj.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testobj | 75 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### subst.test

| Test | Bucket | Result (start) |
|---|---|---|
| subst-11.4 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: foo  \| want: extra characters after close-brace |
| subst-11.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: foo  \| want: extra characters after close-brace |

| Skipped by | Tests | Bucket |
|---|---|---|
| testbytestring | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### switch.test

| Test | Bucket | Result (start) |
|---|---|---|
| switch-13.5 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 - a {can't set "x(x)": variable isn't array} \| want: 1 - - {can't set "x... |
| switch-13.6 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 - - {can't set "y(y)": variable isn't array} \| want: 1 {{0 0}} - {can't ... |

### tailcall.test

| Test | Bucket | Result (start) |
|---|---|---|
| tailcall-1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1::b \| 0:: *::a *::b \| {{1 ::b::moo} {2 ::a::xset}} \| want: 1::b \| 0:: ... |
| tailcall-11c | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: {0 2 3} {0 2 3} \| want: {0 3 2} {0 3 2} |
| tailcall-12.2 | `bug`: the result differs from tclsh 8.6.16 | output: 1: fred alpha 1: inside foo's alpha, v resolves to global level 1: foo's alpha ... |
| tailcall-12.3a0 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: 2 \| want: invalid command name "foo" |
| tailcall-12.3a1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: wrong # args: should be "tailcall command ?arg ...?" \| want:  |
| tailcall-12.3b0 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: 2 \| want: invalid command name "foo" |
| tailcall-12.3b1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: wrong # args: should be "tailcall command ?arg ...?" \| want:  |
| tailcall-14.1 | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "p" \| want: namespace "::ns" not found |
| tailcall-14.1-bc | `message`: an error where tclsh also gives one, with another message | code 1/1: invalid command name "p" \| want: namespace "::ns" not found |

| Skipped by | Tests | Bucket |
|---|---|---|
| testnrelevels | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### tcltest.test

| Test | Bucket | Result (start) |
|---|---|---|
| tcltest-1.1 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: 1 0 \| want: 1 1 |
| tcltest-1.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: 1 0 \| want: 1 1 |
| tcltest-2.0 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: invalid command name "i" \| want: 0 1 0 0 1 |
| tcltest-2.1 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.3 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.4 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.5 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.5a | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.6 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.6a | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-2.7 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: {} {} \| want: body {} |
| tcltest-2.8 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-3.1 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-3.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-3.3 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-3.4 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-3.5 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: invalid command name "match" \| want: foo bar |
| tcltest-4.1 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-4.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-4.3 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-4.4 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-4.5 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-4.6 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: invalid command name "skip" \| want: foo bar |
| tcltest-5.1 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-5.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-5.3 | `feature`: the real 'tcltest' package; the suite runs a stand-in | cleanup: can't unset "::tcltest::testConstraints(tcltestFakeConstraint)": no such variable |
| tcltest-6.1 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-6.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-6.3 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-6.4 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 1/0,2: interpreter named "::tcltest::test::i" already exists, cannot create \| wan... |
| tcltest-6.5 | `feature`: the real 'tcltest' package; the suite runs a stand-in | setup: invalid command name "errorChannel" |
| tcltest-6.6 | `feature`: the real 'tcltest' package; the suite runs a stand-in | setup: invalid command name "errorFile" |
| tcltest-6.7 | `feature`: the real 'tcltest' package; the suite runs a stand-in | setup: invalid command name "outputChannel" |
| tcltest-6.8 | `feature`: the real 'tcltest' package; the suite runs a stand-in | setup: invalid command name "outputFile" |
| tcltest-7.2 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: 0 0 \| want: 1 0 |
| tcltest-7.3 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: 0 0 \| want: 1 0 |
| tcltest-7.4 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: 0 0 \| want: 1 0 |
| tcltest-7.5 | `feature`: the real 'tcltest' package; the suite runs a stand-in | code 0/0,2: 0 0 \| want: 1 1 |
| tcltest-7.6 | `feature`: the real 'tcltest' package; the suite runs a stand-in | setup: can't read "::tcltest::debug": no such variable |

| Skipped by | Tests | Bucket |
|---|---|---|
| (file stopped early, status 0) | 116 | `feature`: the real 'tcltest' package; the suite runs a stand-in |
| expr:!singleTestInterp notWsl | 1 | `feature`: the real 'tcltest' package; the suite runs a stand-in |

### thread.test

| Skipped by | Tests | Bucket |
|---|---|---|
| drainEventQueue | 34 | `internals`: a C test command or package of the Tcl test binary |

### trace.test

| Test | Bucket | Result (start) |
|---|---|---|
| trace-1.11 | `bug`: 'trace': the result differs | code 0/0,2: bar 0 \| want:  |
| trace-1.12 | `bug`: 'trace': the result differs | code 0/0,2: bar 0 \| want:  |
| trace-1.13 | `bug`: 'trace': the result differs | code 0/0,2: 0 {bar 0} \| want: 1 {can't read "x(bar)": no such variable} |
| trace-1.14 | `bug`: 'trace': the result differs | code 0/0,2: 0 {bar 0} \| want: 1 {can't read "x(bar)": no such variable} |
| trace-16.10 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 1 {can't read "x": no such variable} 1 {can't read "y(0)": no such var... |
| trace-16.13 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 0 xyzzy 0 xyzzy 0 xyzzy \| want: 0 {} 1 {can't set "y": upvar refers t... |
| trace-16.14 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 0 xyzzy 0 xyzzy 0 xyzzy \| want: 0 {} 0 xyzzy 0 {} 0 xyzzy |
| trace-16.16 | `bug`: 'trace': the result differs | code 0/0,2: 1 {can't unset "x": no such variable} 1 {can't read "y(0)": no such element... |
| trace-16.2 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 1 {can't read "y(0)": no such element in array} 1 {can't read "y(0)": ... |
| trace-16.6 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 0 xyzzy 0 xyzzy 0 xyzzy \| want: 0 {} 1 {can't set "y": upvar refers t... |
| trace-16.7 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 0 xyzzy 0 xyzzy 0 xyzzy \| want: 0 {} 0 xyzzy 1 {can't read "y(0)": no... |
| trace-16.8 | `bug`: 'trace': the result differs | code 0/0,2: unset 0 {} 1 {can't read "x": no such variable} 1 {can't read "y": no such ... |
| trace-16.9 | `bug`: 'trace': the result differs | code 0/0,2: 0 {} 1 {can't read "y(0)": no such element in array} 1 {can't read "y(0)": ... |
| trace-18.4 | `bug`: 'trace': the result differs | code 0/0,2:  \| want: 1110 |
| trace-26.1 | `bug`: 'trace': the result differs | code 0/0,2: {foo {::foo 1 2} enter} \| want: {foo {foo 1 2} enter} |
| trace-34.4 | `bug`: 'trace': the result differs | code 0/0,2: ::foo::bar exists:  \| want: ::foo::bar exists: ::foo::bar |
| trace-37.2 | `bug`: 'trace': the result differs | code 0/0,2: - * \| want: -* * |
| trace-38.2 | `bug`: 'trace': the result differs | code 0/0,2: - * \| want: -* * |
| trace-39.1 | `bug`: 'trace': the result differs | code 0/0,2: 3 \| 0 0 0 \| want: 3 \| 0 1 1 |
| trace-5.6 | `bug`: 'trace': the result differs | code 0/0,2: x {} array \| want:  |

| Skipped by | Tests | Bucket |
|---|---|---|
| testcmdtrace | 11 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| memory | 3 | `design`: the leak tests compare the bytes of TCL_MEM_DEBUG; the live bytes of the ztcl... |
| testevalobjv | 2 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| emptyTest | 1 | `tcl`: tclsh skips it too |

### unixFCmd.test

| Test | Bucket | Result (start) |
|---|---|---|
| unixFCmd-1.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: error renaming "td1/td2/td3": permission denied |
| unixFCmd-1.7 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: *: permission denied |
| unixFCmd-13.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: root |
| unixFCmd-15.2 | `message`: an error where tclsh also gives one, with another message | code 1/1: could not set group for file "foo.test": group "root" does not exist \| want:... |
| unixFCmd-16.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: could not set owner for file "foo.test": user "root" does not exist \| want... |
| unixFCmd-16.2 | `message`: an error where tclsh also gives one, with another message | code 1/1: could not set owner for file "foo.test": user "root" does not exist \| want: ... |
| unixFCmd-2.2.2 | `design`: 'file link' is outside the root folder model of the file ... | code 1/0,2: could not create new link "tf2": links are not available in the root folder... |
| unixFCmd-2.3 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: could not read "/dev/null": no such file or directory \| want:  |
| unixFCmd-2.4 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: error copying "tf1": permission denied \| want: fifo fifo |

| Skipped by | Tests | Bucket |
|---|---|---|
| emptyTest | 11 | `tcl`: tclsh skips it too |
| readonlyAttr | 4 | `platform`: a property of the host: a second device, a writable home, IPv6 on localhost, ... |
| nonPortable | 3 | `tcl`: tclsh skips it too |
| dontCopyLinks | 1 | `design`: 'file link' is outside the root folder model of the file capability |

### unixFile.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testfindexecutable | 7 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### unixForkEvent.test

| Skipped by | Tests | Bucket |
|---|---|---|
| testfork | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### unixInit.test

| Test | Bucket | Result (start) |
|---|---|---|
| unixInit-1.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: Expected: '127.0.0.1 localhost 44079', Got '' \| want: OK |
| unixInit-3.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 \| want: 0 |
| unixInit-7.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0: couldn't open "/dev/null": no such file or directory \| want:  |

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
| uplevel-8.0 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "::tcl::unsupported::representation" \| want: 5 1 |

### upvar.test

| Test | Bucket | Result (start) |
|---|---|---|
| upvar-5.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: {x1 {} unset} {} \| want: {x1 {} unset} x1 |
| upvar-8.8 | `bug`: the setup or the cleanup of the test fails | cleanup: can't unset "x": no such variable |
| upvar-8.9 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: bad variable name "a": can't create namespace variable that refers ... |

| Skipped by | Tests | Bucket |
|---|---|---|
| testupvar | 8 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### utf.test

| Test | Bucket | Result (start) |
|---|---|---|
| utf-10.45 | `bug`: encodings: the result differs | code 0/0,2: 225 \| want: 60 |
| utf-10.56 | `bug`: encodings: the result differs | code 0/0,2: 65533 \| want: 69632 |
| utf-10.57 | `bug`: encodings: the result differs | code 0/0,2: 65533 \| want: 69632 |
| utf-10.58 | `bug`: encodings: the result differs | code 0/0,2: 65533 \| want: 69632 |
| utf-10.60 | `bug`: encodings: the result differs | code 0/0,2: 65533 \| want: 1114111 |
| utf-10.61 | `bug`: encodings: the result differs | code 0/0,2: 65533 \| want: 1114111 |
| utf-10.62 | `bug`: encodings: the result differs | code 0/0,2: 65533 \| want: 1048575 |

| Skipped by | Tests | Bucket |
|---|---|---|
| testutfnext | 152 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testutfprev | 103 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testbytestring | 26 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| ucs2 | 17 | `platform`: a constraint of another platform or word size |
| testnumutfchars | 15 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| utf16 | 15 | `design`: ztcl strings hold full code points, as in Tcl 9; Tcl 8.6 uses UTF-16 surrogates |
| testgetunichar | 12 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| teststringobj | 9 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| pre388 | 2 | `tcl`: the test file sets the constraint false, or it is false in tclsh 8.6 on Linux |
| pairsTo4bytes | 1 | `internals`: a C test command or package of the Tcl test binary |
| testfindfirst | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testfindlast | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### util.test

| Test | Bucket | Result (start) |
|---|---|---|
| util-14.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: NaN \| want: -NaN |
| util-14.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: NaN \| want: -NaN(3456789abcdef) |
| util-3.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: #\ \\\{\ \\ 1 \| want: \#\ \\\{\ \\ 1 |
| util-3.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: #\{ # a \| want: \#\{ # a |
| util-3.5.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2:  \| want: # |
| util-4.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: a b\ c \| want: a b\  c |
| util-4.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: a b\ c \| want: a b\  c |
| util-4.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: a b\\ c \| want: a b\\  c |
| util-5.40 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 1 \| want: 0 |
| util-5.41 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| util-5.43 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| util-5.44 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 \| want: 1 |
| util-7.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 12 \| want: 12 6 |
| util-7.3 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: {0 8} 12 \| want: {1 {can't set "tcl_precision": can't modify precision fro... |
| util-9.2.1 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: d \| want: * |
| util-9.2.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: d \| want: * |
| util-9.5.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/1: c \| want: * |

| Skipped by | Tests | Bucket |
|---|---|---|
| testdoubledigits | 126 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testdstring | 10 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testprint | 6 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testbytestring | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |
| testconcatobj | 1 | `internals`: a C test command of the Tcl test binary, with no stand-in yet |

### var.test

| Test | Bucket | Result (start) |
|---|---|---|
| var-1.15 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: 0 2 0 3 1 {can't set "foo(3)": variable isn't array} \| want: 0 2 1 {can't ... |
| var-1.16 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "result": no such variable \| want: 0 2 1 {can't set "foo": upva... |
| var-1.17 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "result": no such variable \| want: 0 2 1 {can't set "foo": upva... |
| var-1.18 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: can't read "result": no such variable \| want: 0 2 1 {can't set "foo": upva... |
| var-7.7 | `bug`: the result differs from tclsh 8.6.16 | code 0/1:  \| want: can't define "sev:::en": parent namespace doesn't exist |
| var-7.9 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: ::test_ns_var2::x 1 0 0 {1 {can't read "test_ns_var2::y": no such variable}... |
| var-8.2 | `bug`: the result differs from tclsh 8.6.16 | code 0/0,2: {} {} \| want: {} {::test_ns_var::v {} unset} |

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
| zlib-1.3 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: invalid command name "zlib::pkgconfig" \| want: zlibVersion |
| zlib-1.4 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: package zlib is not present \| want: 2.0.1 |
| zlib-10.0 | `message`: an error where tclsh also gives one, with another message | code 1/1: zlib push is not supported yet: use zlib compress, deflate, or gzip on the wh... |
| zlib-10.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-10.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-11.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-11.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-11.3 | `message`: an error where tclsh also gives one, with another message | code 1/1: zlib push is not supported yet: use zlib compress, deflate, or gzip on the wh... |
| zlib-12.1 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-12.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-13.1 | `bug`: the setup or the cleanup of the test fails | setup: zlib push is not supported yet: use zlib compress, deflate, or gzip on the whole... |
| zlib-13.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-15.1 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-4.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: bad option "-header": must be -headerVar \| want: abcdefabcdefabcdefabcdefa... |
| zlib-7.0 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-7.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.10 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-7.11 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-7.12 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-7.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.3 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.4 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.5 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.6 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.7 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.8 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib stream is not supported yet: use zlib compress, deflate, or gzip on th... |
| zlib-7.9 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-8.1 | `bug`: the setup or the cleanup of the test fails | cleanup: can't read "f": no such variable |
| zlib-8.11 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-8.12 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-8.13 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-8.14 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-8.15 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-8.16 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.17 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.18 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.19 | `message`: an error where tclsh also gives one, with another message | code 1/1: zlib push is not supported yet: use zlib compress, deflate, or gzip on the wh... |
| zlib-8.2 | `bug`: the setup or the cleanup of the test fails | cleanup: can't read "f": no such variable |
| zlib-8.20 | `message`: an error where tclsh also gives one, with another message | code 1/1: zlib push is not supported yet: use zlib compress, deflate, or gzip on the wh... |
| zlib-8.21 | `message`: an error where tclsh also gives one, with another message | code 1/1: zlib push is not supported yet: use zlib compress, deflate, or gzip on the wh... |
| zlib-8.22 | `message`: an error where tclsh also gives one, with another message | code 1/1: zlib push is not supported yet: use zlib compress, deflate, or gzip on the wh... |
| zlib-8.3 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.4 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.5 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.6 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.7 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.8 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-8.9 | `bug`: the setup or the cleanup of the test fails | setup: zlib stream is not supported yet: use zlib compress, deflate, or gzip on the who... |
| zlib-9.1 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.10 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.11 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.2 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.4 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.5 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.6 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.7 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.8 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |
| zlib-9.9 | `bug`: the result differs from tclsh 8.6.16 | code 1/0,2: zlib push is not supported yet: use zlib compress, deflate, or gzip on the ... |

| Skipped by | Tests | Bucket |
|---|---|---|
| knownBug | 1 | `tcl`: tclsh skips it too |
| recentZlib | 1 | `feature`: ztcl has no zlib::pkgconfig, so the test file cannot read the version of zlib |
