# Tests in Tcl

This page has the design of the Tcl unit tests, the tests that moved from Zig, and the plan for the Zig tests that stay (ztcl#1682). The goal is a clean test tree: a test of a script is a Tcl file, and a Zig test checks only what a script cannot reach.

## The test host

The test host is the program `ztcl-tcl-tests`. Its code is in `src/testhost.zig`, and its root is `tools/build/tcl_tests.zig`.

- The host reads the `.tcl` files of `tests/unit/` at run time. A change of a test needs no compile. Only a change of the Zig code builds the host again.
- Each file runs in an interpreter of its own, with the command `test`.
- Each case runs its script in a new interpreter, or in the interpreter of the case before with `-interp same`.
- The files run on one thread for each core, with the longest file first. Each thread has its own allocator, and the host checks each allocator for leaks at the end.
- A failure has the file, the line of the case, and the name of the case.

The commands:

| Command | What it does |
|---|---|
| `zig build test` | Runs the unit tests of Zig and the host on `tests/unit/`. |
| `zig build tcl-tests` | Runs the host on `tests/unit/` only. |
| `zig build test-bin` | Installs the host as `zig-out/bin/ztcl-tcl-tests`. |
| `zig-out/bin/ztcl-tcl-tests ?-j N? PATH...` | Runs the files or folders that you give. Edit a file and run it again with no build. |
| `tclsh8.6 tools/suite/unit-tclsh.tcl ?-v? PATH...` | Runs the same files in tclsh. The dev check `unit-tclsh` runs it on `tests/unit/`. |

### The format of a case

```tcl
test NAME SCRIPT RESULT ?-key value ...?
test NAME SCRIPT -error MESSAGE ?-key value ...?
```

| Option | What it does |
|---|---|
| `-setup SCRIPT` | Runs before SCRIPT in the same interpreter. An error in it fails the case. |
| `-interp same` | Runs in the interpreter of the case before. |
| `-limit N` | The compute limit of SCRIPT: N compute units, or `none`. The default is 10,000,000. |
| `-tcl 8.6`, `-tcl 9.1` | The Tcl release of the interpreter. |
| `-allow NAMES` | The capabilities of the interpreter, such as `package,interp`. |
| `-errorcode CODE` | The error code that an error case must give. |
| `-needs coro`, `-needs module:NAME` | Skips the case in a build with no coroutines, or with no built-in module NAME. |
| `-ztcl REASON` | The case shows a behavior of ztcl only. tclsh must give another result. |
| `-notclsh REASON` | tclsh cannot run the case, for example because it crashes. |

A file is a Tcl script, so a file can have procs and loops that make cases. A case name with `/N` is case N of the Zig test with that name.

### Both ways

A Zig test can run Tcl cases through the same host: `testhost.runSource(gpa, name, text, &report)` runs the text of a file and fills a report with the counts and the failures. The test "a Zig test runs Tcl cases through the host" in `src/testhost.zig` is an example. A test with a part in Zig and a part in Tcl can use this.

### Test-only commands

The next step gives the host test-only commands in the namespace `ztcl::test`. The host registers them in the interpreter of each case. Only `src/testhost.zig` registers them, and only the host program and the unit tests import that file. The `ztcl` program, the library, and the wasm build do not have them. The section [The Zig tests that stay](#the-zig-tests-that-stay) lists the commands for each group of tests.

### The check in tclsh

`tools/suite/unit-tclsh.tcl` runs each case in a child interpreter of tclsh 8.6, with a time limit of 10 seconds. It skips the cases with `-tcl 9.1`, `-needs module:NAME`, or `-notclsh`. It ignores `-limit` and `-allow`. It fails when a case without `-ztcl` gives another result, or when a case with `-ztcl` gives the expected result.

On 2026-12-06 tclsh 8.6.16 gives the expected result for 1,207 cases. 22 cases have `-ztcl`, and tclsh skips 254 cases: 29 with `-notclsh`, and the others with `-tcl 9.1`. The reason of each mark is in its case. The groups of the marks:

- Commands and options of ztcl only: `clamp`, `lerp`, `noise3`, `ztcl::tensor`, `oo::Link`, `interp create -tcl`.
- Differences in a child interpreter of tclsh: `break` and return codes above 4 at the top level of `interp eval`, `tcl_precision`, and an `eval` in a deleted interpreter.
- Differences of ztcl from tclsh 8.6.16: the order of `array get`, the text of `array statistics`, a character above U+FFFF, a group in a lookahead of `regexp`, a count past the end of `binary scan`, the error of `fileevent` for an empty event name, and two errors of recursion.
- Cases that crash tclsh, or run too long in it: a native stack of 100,000 levels or more, an exponential glob match, and loops that stop at the compute limit.

## What moved

110 Zig tests became 1,483 cases in 14 files. `tests/unit/` runs in 1.5 s on 8 cores in a Debug build. [tests-in-tcl-map.tsv](tests-in-tcl-map.tsv) gives the file of each Zig test and its count of cases.

| File | Zig tests | Cases |
|---|---|---|
| `binary.tcl` | 7 | 104 |
| `bytecode.tcl` | 13 | 99 |
| `caps.tcl` | 8 | 9 |
| `control.tcl` | 1 | 20 |
| `coro.tcl` | 1 | 18 |
| `dict.tcl` | 4 | 41 |
| `expr.tcl` | 4 | 115 |
| `lists.tcl` | 11 | 144 |
| `namespaces.tcl` | 7 | 81 |
| `oo.tcl` | 4 | 20 |
| `parser.tcl` | 5 | 62 |
| `procs.tcl` | 11 | 132 |
| `strings.tcl` | 7 | 194 |
| `tcl9.tcl` | 27 | 444 |
| **Total** | **110** | **1,483** |

The tree had 1,337 Zig tests before the move. It has 1,228 after the move: 1,227 that stay and the test of the host.

`info cmdcount` gives a negative count in an interpreter whose embedder sets the field `compute_limit`, because `cmd_base` stays at its maximum. The case of `info cmd` in `tcl9.tcl` uses `-limit none` for this reason.

## The Zig tests that stay

A scan of the body of each test puts it in one group, in the order of the table. The counts are approximate. A test can match more than one group, and the scan gives it the first group that it matches.

| Group | Tests | Main files | Next step |
|---|---|---|---|
| Scripts in other shapes | 135 | `tests.zig` 38, `audio/` 16, `typeset/` 11, `probe_tests.zig` 10, `sysinfo_tests.zig` 9, `meter_tests.zig` 8 | Move them. They loop over cases or releases, or use a helper of their file. Most need no new command. A fake clock, a fake device, or a fake event source needs a command such as `ztcl::test::clock set MS` or `ztcl::test::device add`. |
| Limits and memory | 59 | `tests.zig` 25, `tensor/` 10, `observe_tests.zig` 4, `thread_tests.zig` 4 | Add options `-memory N` and `-depth N` to `test`, and the commands `ztcl::test::units` (the compute units of the case so far) and `ztcl::test::memory` (the bytes of the heap). A test of the allocator, such as a failed allocation at each point, stays in Zig. |
| Capabilities on host resources | 131 | `tests.zig` 40, `thread_tests.zig` 11, `pty_tests.zig` 7, `dns_tests.zig` 6, `launch_tests.zig` 6, `memfs_tests.zig` 6 | Add an option `-root` that gives the case a new root folder, and that the host deletes after the case. Tests of files, channels, and `exec` can then move. Tests of threads, isolates, and VMs stay in Zig: they check the state of the host between steps. |
| Embedder API | 101 | `tests.zig` 41, `cext/` 13, `audio/` 6, `shell/` 5, `vm_tests.zig` 5 | Stay in Zig. They check `register`, the output callback, the hooks of the clock and of the environment, and the C API. A test that only uses a native command to reach a state can use a command of `ztcl::test` in its place. |
| JIT code and JIT agreement | 148 | `jit/` 141 | Add an option `-jit` that runs the case with the JIT at threshold 0 and with no JIT, and compares the result, the error, the compute units, and the memory count. The tests of the code generator, of the encoders of instructions, and of the memory of the JIT stay in Zig. |
| Library internals with no interpreter | 654 | `vm/` 87, `cloud/` 60, `cli/` 44, `tls/` 44, `audio/` 25, `shell/` 25, `image/` 24, `cext/` 22 | Stay in Zig. They test parsers, encoders, codecs, and kernels with no Tcl in them. A module command that reaches the same code, such as `ztcl::json`, can have Tcl tests in addition. |
| **Total** | **1,228** | | |

The order of the next steps:

1. Move the scripts in other shapes that need no new command.
2. Add `-memory`, `-depth`, `ztcl::test::units`, and `ztcl::test::memory`, and move the tests of limits.
3. Add `-root`, and move the tests of files, channels, and `exec`.
4. Add `-jit`, and move the tests of JIT agreement that only compare scripts.
