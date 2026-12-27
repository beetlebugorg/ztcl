# References

ztcl is a Tcl interpreter in Zig. It follows the language rules and the command behavior of Tcl, and the test files of Tcl measure it. Where a rule of Tcl is in its C source and not in a manual page, the code of ztcl follows that source under the Tcl/Tk license, in its own structure, and this page names the file and the function of Tcl. It has no code of another Tcl implementation.

## The language and its tests

### The Tcl language and the core commands

Tcl, John Ousterhout and the Tcl Core Team. https://www.tcl-lang.org/ and https://github.com/tcltk/tcl, tag `core-8-6-16`. The rules of the language are in the manual page `Tcl.n` (the "Dodekalogue").

The `http` package 2.10.2 and the package `tcl::idna` 1.0.1 of Tcl 9.1 mode (`src/lib/http.tcl`, `src/lib/idna.tcl`) follow the names, the options, and the error texts of `library/http/http.tcl` and `library/cookiejar/idna.tcl` of Tcl 9.1. The code is new (#2285). The package `http` 2.9.8 of Tcl 8.6 mode (`src/lib/http8.tcl`) follows the manual page `http.n`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `src/interp/` implements the 12 rules of `Tcl.n`. The commands of `src/cmds.zig`, `src/expr.zig`, and `src/format.zig` give the results and the error messages of Tcl 8.6, so that a script for Tcl runs the same. The results in `src/tests.zig` come from `tclsh` 8.6.16. The authors read the manual pages and the output of `tclsh`. It copies no C code of Tcl.

### The test files of Tcl

The `tests/*.test` files of the Tcl source. https://github.com/tcltk/tcl/tree/core-8-6-16/tests

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `./dev suite run` runs the test files on the Zig interpreter and prints the counts for each file. The files are not in the ztcl repository; the script reads them from a copy of the Tcl source. `tools/suite/tcltest.tcl` is a new, small stand-in for the `tcltest` package (the `test`, `testConstraint`, `customMatch`, and `cleanupTests` commands). It has no code of the package. `tools/suite/suite-count.tcl` counts the tests of each file with a `tclsh`.

### The commands added for the test files

The manual pages `trace.n`, `namespace.n`, `mathop.n`, `mathfunc.n`, `prefix.n`, `array.n`, `subst.n`, `try.n`, and `binary.n` of Tcl 8.6.16.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `src/trace.zig`, `src/ns.zig`, `src/mathns.zig`, `src/extra.zig`, and `src/more.zig` follow the behavior in these pages, the results of `tclsh` 8.6.16, and the expected results of the test files. They have no C code of Tcl.

### The benchmarks of Tcl

tclbench, Jeffrey Hobbs and the Tcl Core Team. https://github.com/tcltk/tclbench, commit `dda1bacf8bd70ece37371d0309bf125501fd565c`. `libbench.tcl` has "Copyright (c) 2000-2001 Jeffrey Hobbs". The repository has no license file.

**How ztcl uses it:** `tools/bench/tclbench.tcl` clones tclbench at that commit into a work folder, writes a copy of `libbench.tcl` there with a recorder of the result of each benchmark, and runs the `.bench` files in ztcl and in tclsh. [Performance](../performance.md) has the results. The ztcl repository has no file and no code of tclbench.

### Unicode character classes

The Unicode Character Database 17.0.0. https://www.unicode.org/Public/17.0.0/ucd/

**License:** the Unicode License V3, [licenses/unicode-license.txt](../../licenses/unicode-license.txt).

**How ztcl uses it:** `tools/gen/ucd-case.tcl` reads `UnicodeData.txt` (the general category and the simple uppercase, lowercase, and titlecase maps) and writes `src/ucd_case.zig`, the case maps and the classes upper, lower, and title of `src/ucd.zig`. It leaves out each map to a longer UTF-8 form, as Tcl does. A test of `src/ucd.zig` checks each code point from 0 to 0x1FFFF against the output of `tools/suite/case-check.tcl` in tclsh 9.0.4. The other classes of `src/ucd.zig` are a small hand-written model of the common blocks.

### Errors of file commands in Tcl 9.1

`Tcl_ErrnoMsg` of `generic/tclPosixStr.c` and `GetPermissionsAttribute` of `unix/tclUnixFCmd.c` in Tcl 9.1, https://github.com/tcltk/tcl (ztcl#2282).

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** In Tcl 9.1 mode, `src/filecmd.zig`, `src/fsroot.zig`, and `src/fileattr.zig` word the error of EEXIST as `file exists`, and write `file attributes -permissions` as `0o472`. Tcl 8.6 mode keeps the old text. The rules follow Tcl; the code is new and has no C code of Tcl.

## Methods

### Gradient noise

Ken Perlin, "Improving Noise", SIGGRAPH 2002. https://doi.org/10.1145/566654.566636

**License:** Paper

**How ztcl uses it:** `src/noise.zig` uses the method of the paper: a gradient at each corner of the cell from 12 edge directions, and the fade curve 6t^5 - 15t^4 + 10t^3. ztcl has its own code, and uses a hash of the corner in place of the table of the paper.

### Longest match and the split of a span

Henry Spencer, the regular expression package of Tcl, described in `re_syntax.n` and in `generic/regexp` documentation of the Tcl source.

**License:** BSD style

**How ztcl uses it:** `src/regex.zig` uses the idea of two phases: find the span of the match, then split the span over the parts of the pattern. It has its own code and no code of that package.

### A regular expression as a small program

Russ Cox, "Regular Expression Matching: the Virtual Machine Approach", 2009. https://swtch.com/~rsc/regexp/regexp2.html

**License:** Article

**How ztcl uses it:** `src/regex.zig` compiles a pattern to a program of the kind in the article (`char`, `split`, `jmp`, `match`) and runs it with a Thompson simulation. ztcl has its own code. It adds the sets, the assertions, lookahead, and the compute limit. The syntax follows the manual page `re_syntax.n` of Tcl.

### Copying collection

C. J. Cheney, "A Nonrecursive List Compacting Algorithm", Communications of the ACM 13(11), 1970. https://doi.org/10.1145/362790.362798

**License:** Paper

**How ztcl uses it:** `src/compact.zig` uses the idea of the paper: it copies the reachable objects to a new space with no recursion and keeps a map from each old object to its copy. ztcl has its own code, and uses a work list in place of the scan pointer of the paper.

### Hash tables with linear probing

Donald E. Knuth, The Art of Computer Programming, Volume 3, section 6.4.

**License:** Book

**How ztcl uses it:** `src/dict.zig` uses open addressing with linear probing. ztcl has its own code. The hash function is `std.hash.Wyhash` of the Zig standard library.

### Copy on write with one holder

The manual page `Object.3` of Tcl 8.6 (`Tcl_IsShared`, `Tcl_DuplicateObj`). https://www.tcl-lang.org/man/tcl8.6/TclLib/Object.htm

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** Tcl counts the references of a value and changes a list in place when the count is one. ztcl has no counts. A cell owns its list after the first `lset`, and the compiler keeps the ownership when the bytecode proves that no other place gets the list: a load that an `access` reads at once, and a result that no code reads (`src/vm.zig`). The authors read the manual page and copied no code.

### Big integer arithmetic

`std.math.big.int` of the Zig standard library.

**License:** MIT. The text is in `licenses/zig-std-MIT.txt`.

**How ztcl uses it:** `src/bigint.zig` calls it for the arithmetic. The results and the error messages follow `tclsh` 8.6.16.

### Substring search

R. Nigel Horspool, "Practical fast searching in strings", Software: Practice and Experience 10(6), 1980.

**License:** Paper

**How ztcl uses it:** `string first` and `string last` in `src/cmds.zig` use the skip table of the paper, forward and in reverse. ztcl has its own code. Each compare of the needle uses units of the compute limit.

### The error function

`src/math/erf.c` of musl libc, from the copy in `lib/libc/musl` of Zig 0.17.0. It comes from `s_erf.c` of FreeBSD msun and the fdlibm of Sun Microsystems (1993). Online: https://git.musl-libc.org/cgit/musl/tree/src/math/erf.c

**License:** MIT for musl. The text is in `licenses/musl-MIT.txt`. The notice of Sun permits use, copy, change, and distribution with the notice kept, and `src/math9.zig` keeps it.

**How ztcl uses it:** `erf()` and `erfc()` of Tcl 9.1 in `src/math9.zig` are a port of the two functions to Zig, with the same constants and intervals. The results and the error messages of the other math functions of Tcl 9.1 follow the manual page `mathfunc.n` of Tcl 9.1.0, TIP 521, TIP 745, and the output of tclsh 9.1.0.

### The functions of doubles

`src/math/exp.c` and `exp_data.c` of musl libc (Copyright (c) 2018, Arm Limited, MIT), from the copy of musl in the lib folder of TinyGo 0.44.0, for `exp` (#1607), and `src/math/pow.c` and `pow_data.c` of the same copyright and license, from the musl of the lib folder of Zig 0.17.0, for `pow` (#2514). Online: https://git.musl-libc.org/cgit/musl/tree/src/math/exp.c. `compiler_rt/log.zig`, `log10.zig`, `sin.zig`, `cos.zig`, `tan.zig`, `trig.zig`, `rem_pio2.zig`, and `rem_pio2_large.zig`, and `std/math/cosh.zig`, `sinh.zig`, and `expo2.zig` of Zig 0.17.0. The compiler-rt files are ports of musl libc (`src/math/*.c`).

**License:** MIT for Zig and musl (`licenses/zig-std-MIT.txt`, `licenses/musl-MIT.txt`), BSD 3-Clause for Go (`licenses/go-BSD-3-Clause.txt`). The files keep these licenses in their SPDX lines, and `src/libm/NOTICE` has the texts and the notice of fdlibm.

**How ztcl uses it:** `src/libm/` has the f64 functions of these files, with `@exp` and `@log` of `std.math` replaced by the ported functions. `expr` and the point procs call them in place of the builtins of Zig, which call the libm of the host when the program links libc. So the native build on each host and a point proc compiled to WebAssembly give the same bits (#1444).

## Not used

Jim Tcl (https://jim.tcl-lang.org/, BSD 2-Clause) is a small Tcl in C. The authors did not read its source for this interpreter, and ztcl has no code of it.

## Code in the binaries

The ztcl binaries contain the Zig standard library. It has ports of code from other projects. The license texts are in `licenses/`.

| Source | Use | License text |
|---|---|---|
| Zig standard library | All of ztcl | `licenses/zig-std-MIT.txt` |
| musl libc | Math functions of `std.math`, `erf` and `erfc` in `src/math9.zig`, and `src/libm/` | `licenses/musl-MIT.txt` |
| Go | `std.fmt.parseFloat` and `std.math.pow` | `licenses/go-BSD-3-Clause.txt` |
| ARM optimized-routines | `std.math.acos`, `std.math.atan` | `licenses/arm-optimized-routines.txt` |

## Origin

The authors wrote ztcl in the zslice source tree and moved it to this repository. ztcl uses no other zslice code.

### The stubs tables of Tcl 8.6

The headers `generic/tclDecls.h`, `generic/tclIntDecls.h`, `generic/tclPlatDecls.h`, and `generic/tclIntPlatDecls.h` of the Tcl source, tag `core-8-6-16`, and the `declare` lines of `generic/tcl.decls` and `generic/tclInt.decls`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** the spike of `docs/dev/cext-tasks/` ([`tools/cext-spike/slots.py`](https://github.com/beetlebugorg/ztcl/tree/011488d898bbaa269ee497cb4c754d24f98a43c0/tools/cext-spike/slots.py)) reads the slot numbers and the signatures from the output of the C preprocessor on these headers at build time. `src/cext/wasm_stubs.zig` has the slot numbers, the signatures, and the layouts of `Tcl_Obj`, `Tcl_ObjType`, `Tcl_DString`, the public part of `Tcl_Interp`, and `TclStubs`, from these headers and `generic/tcl.h`. It has its own code for each slot, and the error messages follow the text of Tcl 8.6. The tools copy no code of Tcl. The spike also runs the Tcl binding of SQLite (`tclsqlite.c`, public domain) and the SQLite test files as data. ztcl does not build them.

`src/cext/` follows the same headers for the native path of C packages. `tools/cext/stubs.tcl` writes the slot numbers and the field names of the four tables to `src/cext/slots.zig`. `cext.Shadow` has the layout of the first four fields of `struct Interp` of `generic/tclInt.h`, which `Tcl_InitStubs` of `generic/tclStubLib.c` reads. The C signatures of the slot functions follow the declarations of `tclDecls.h`. The behavior of `load` follows the manual page `load.n`, the rule of `generic/tclLoad.c` that matches a file and a package name, and the messages of tclsh 8.6.16, checked by `tools/cext/check.tcl`. The Zig code is new, and no code of Tcl is in it. The test packages of `tests/cext/` link the stub library of the Tcl of the host, `libtclstub8.6.a`, as each Tcl package does.

### The headers of Tcl 8.6 in the SDK of libztcl

The headers `generic/tcl.h`, `generic/tclDecls.h`, `generic/tclPlatDecls.h`, `generic/tclTomMath.h`, and `generic/tclTomMathDecls.h` of the Tcl source, tag `core-8-6-16`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), and the SDK installs them in `share/doc/libztcl/tcl-license.txt`.

**How ztcl uses it:** `packaging/libztcl/include/` has the five files with no change, at the request of the maintainer, so that C programs and extensions compile against libztcl (issue #246, [docs/libztcl.md](../libztcl.md)). `zig build libztcl` installs them in `include/tcl8.6`. They and the headers of 9.0 and 9.1 below are the copies of Tcl files in the repository. No ztcl code includes them. The stub library `src/tclstub.zig` is new code: it follows the manual page `Tcl_InitStubs.3` and the layouts of these headers, and it has no code of `generic/tclStubLib.c`. `lib/tclConfig.sh` and the `.pc` files of the SDK have the variable names of the files that Tcl installs, with new values.

### The headers of Tcl 9.0 in the SDK of libztcl

The same five headers of the Tcl source, tag `core-9-0-4`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `packaging/libztcl/include9.0/` has the five files with no change, for the kit of `zig build libztcl -Dtcl-api=9.0` (issue #1366). The build installs them in `include/tcl9.0` and `include`. No ztcl code includes them.

### The headers of Tcl 9.1 in the SDK of libztcl

The same five headers of the Tcl source, tag `core-9-1-0`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `packaging/libztcl/include9.1/` has the five files with no change, for the kit of 9.1, the default of `zig build libztcl` (issue #2401). The build installs them in `include/tcl9.1` and `include`. No ztcl code includes them. For 9.1, `src/tclstub.zig` follows the checks of `Tcl_InitStubs` that the manual page of Tcl 9.1 gives: the magic value of the interp and the name `tcl`.

### The syntax errors of expressions

The function `ParseExpr` and the function `ParseLexeme` of `generic/tclCompExpr.c` of the Tcl source, tag `core-8-6-16`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `src/expr_diag.zig` reads an expression with a syntax error the way this parser of Tcl reads it: the same lexemes, the same precedence levels, and the same checks at each operator. So the message, the `_@_` mark, the part of the expression in the message, and the -errorcode `TCL PARSE EXPR` are the ones of Tcl 8.6.16. The Zig code is new, and no code of Tcl is in it. `parseExpr.test` checks the messages.

### The system encoding of a locale

The function `TclpSetInitialEncodings`, the function `Tcl_GetEncodingNameFromEnvironment`, and the table `localeTable` of `unix/tclUnixInit.c` of the Tcl source, tag `core-8-6-16`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** in tclsh mode, `fromEnvironment` of `src/enc.zig` gives the system encoding from `LC_ALL`, `LC_CTYPE`, or `LANG`, the way tclsh does on Unix: the same order of the variables, the same names of locales, and the same encoding for a locale with no known name. `locale_table` has the entries of `localeTable`, with no entry of HP-UX. The test `unixInit-3.2` checks only one locale, so the tests do not give the other names. The Zig code is new.

## The fonts of the docs site

[The fonts of the site](fonts.md) lists the Inter and IBM Plex Mono files of `docs/site/fonts/`, their releases, their SHA-256, and their license, the SIL Open Font License 1.1.

### The search by halves of lsearch

`Tcl_LsearchObjCmd` of `generic/tclCmdIL.c`, Tcl 9.1.0 (tag `core-9-1-0`).

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `cmdLsearch` of `src/listcmd.zig` searches by halves for `-sorted` and `-bisect` with no `-all` and no `-not`, with the rules of this function: the bounds start one group below `-start` and at the end of the list, an equal item moves the search left for `-sorted` and right for `-bisect`, and `-bisect` with no equal item gives the lower bound. So a list out of order gives the index of tclsh. The Zig code has its own structure.

### The view of a long range of a list

`ListSpanMerited` of `generic/tclListObj.c` in Tcl 9.1.0: the rule of when a range of a list is a span of the same storage. `value.sublist` uses the same three limits: 101 items or more, at least half of the used items, and at least 3/8 of the buffer.

**License:** Tcl/Tk License (BSD style), in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

### The encoding tables

The `.enc` files of `library/encoding` of Tcl 9.1.0 (tag `core-9-1-0`), https://github.com/tcltk/tcl/tree/core-9-1-0/library/encoding.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), which each release archive has.

**How ztcl uses it:** `zig build encpack` packs the 83 files with no change into `src/encdata/encodings.bin` (one deflate stream, the format of `src/tzdata.zig`). `src/encdata.zig` puts that file in the build, and `src/enc.zig` reads a table from it when no folder of `encoding dirs` has the file of the encoding. The parser of the files is the code of ztcl.

### The generator of rand

`TclRand` and `ExprSrandFunc` of `generic/tclBasic.c`, Tcl 9.1.0 (tag `core-9-1-0`), https://github.com/tcltk/tcl/blob/core-9-1-0/generic/tclBasic.c: the minimal standard generator of Park and Miller, with the constants 16807, 2147483647, 127773, and 2836, and the seed rules of `srand`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), which each release archive has.

**How ztcl uses it:** `nextRand` and `srandOf` of `src/expr.zig` follow the two functions, so `srand(N)` and `rand()` give the numbers of tclsh (#1673). A new interpreter has the seed 1, not a seed from the clock.

### min and max of init.tcl

The procs `::tcl::mathfunc::min` and `::tcl::mathfunc::max` of `library/init.tcl` of Tcl 8.6.16 (tag `core-8-6-16`), https://github.com/tcltk/tcl/blob/core-8-6-16/library/init.tcl (TIP 255).

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), which each release archive has.

**How ztcl uses it:** `::safe::MathFuncs` of `src/lib/safe.tcl` defines the same two procs in a child of `safe::interpCreate`, as the Safe Base of Tcl does when the child runs init.tcl, so their aliases of a plain safe child go away (safe-3.2).

### timer, tcl::process, and the channel rules of Tcl 9.1

`TclProcessCmd` and its helpers of `generic/tclPipe.c`, the timer commands of `generic/tclTimer.c`, the access-mode and option checks of `generic/tclIOCmd.c` and `generic/tclIO.c`, and the zlib channel rules of `generic/tclZlib.c`, Tcl 9.1.0 (tag `core-9-1-0`), https://github.com/tcltk/tcl/tree/core-9-1-0/generic.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt).

**How ztcl uses it:** `src/proc.zig` (`cmdProcess`), `src/event.zig` (timer), `src/chan.zig`, `src/sock.zig`, and `src/zlib.zig` follow the rules and messages of these functions, in the structure of ztcl. The wait of `tcl::process status -wait` polls and checks the limits, where Tcl blocks.
### Core rules of Tcl 9.1

The functions `Tcl_TimeRateObjCmd` of `generic/tclCmdMZ.c`, `ExpandedOptions` and `TclMergeReturnOptions` of `generic/tclResult.c`, `ArrayObjNext` of `generic/tclVar.c`, and `TclObjGetFrame` of `generic/tclProc.c`, at the tag `core-9-1-0`, https://github.com/tcltk/tcl/tree/core-9-1-0/generic (TIP 622 and later changes of 9.1).

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), which each release archive has.

**How ztcl uses it:** With `--tcl 9.1`, `timerate`, `return -options`, `array for`, and the level words of `uplevel` and `upvar` follow the same rules. The code is written in the structure of ztcl, and each place has a comment that names the function.

### The scan of clock in Tcl 9.1

The functions `ClockValidDate` and `ClockAssembleJulianDay` of `generic/tclClock.c` and `ClockScan`, `DetermineGreedySearchLen`, and `FindTokenBegin` of `generic/tclClockFmt.c`, at the tag `core-9-1-0`.

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), which each release archive has.

**How ztcl uses it:** With `--tcl 9.1`, `clock scan -format` fails on an ambiguous day, the groups of fields take the same precedence, and a numeric field leaves digits for the fields after it, by the same rules. The code of `src/clock.zig` is written in the structure of ztcl.

### The helper script of TclOO

`library/tclOOScript.tcl` of Tcl 9.1.0 (tag `core-9-1-0`), https://github.com/tcltk/tcl/blob/core-9-1-0/library/tclOOScript.tcl, embedded as `generic/tclOOScript.h`: the helpers `callback`, `mymethod`, `classvariable`, `link`, and `initialise`, and the metaclasses `oo::singleton` and `oo::abstract` (TIP 478).

**License:** Tcl/Tk License (BSD style). The terms are in [`licenses/tcl-license.txt`](../../licenses/tcl-license.txt), which each release archive has.

**How ztcl uses it:** `script` of `src/oo_prelude.zig` has the same procs and error texts, in the 9.1 mode only. The 8.6 mode has none of them.
