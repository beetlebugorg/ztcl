# Unit tests in Tcl

These files test the Tcl language and its commands. Each test is one line: a name, a script, and the result that it must give. This is the place for a new test of a command. You need no Zig and no build to add one.

```tcl
test lists/3 {lindex {a b c} 1} b
test lists/12 "llength \"a {b\"" -error {unmatched open brace in list}
```

## How it works

Take the first line above:

1. The program `ztcl-tcl-tests` (`src/testhost.zig`) reads the files of this folder and runs each one on a thread, in an interpreter that has the command `test`.
2. `test` makes a new, empty interpreter and runs `lindex {a b c} 1` in it.
3. It compares the result with `b`. A difference prints the file, the line, and the name of the test.

A file is a normal Tcl script, so it can use procs and loops to make tests.

## Where to look

| To test | Open |
|---|---|
| Lists, strings, dicts, `binary` | `lists.tcl`, `strings.tcl`, `dict.tcl`, `binary.tcl` |
| `expr` and numbers | `expr.tcl` |
| Procs, control flow, coroutines | `procs.tcl`, `control.tcl`, `coro.tcl` |
| Namespaces and objects (TclOO) | `namespaces.tcl`, `ns-delete.tcl`, `oo.tcl` |
| The parser and the compiled code | `parser.tcl`, `bytecode.tcl` |
| New commands of Tcl 9 | `tcl9.tcl` |
| What a sandboxed script may reach | `caps.tcl` |
| `ztcl::tensor` and `ztcl::train` | `tensor-grad.tcl`, `train.tcl` |

Options go after the expected result. The ones that you need most:

| Option | Description |
|---|---|
| `-setup SCRIPT` | Runs first, in the same interpreter. |
| `-interp same` | Continues in the interpreter of the test before. |
| `-tcl 8.6` | Tests the behavior of that Tcl release. |
| `-allow NAMES` | Turns on capabilities, such as `package,interp`. |
| `-limit N` | Sets the compute limit of the script. |
| `-ztcl REASON` | Marks a result that differs from the original Tcl on purpose. |

The top of `src/testhost.zig` has the full list.

## What to watch out for

- The original Tcl decides what is right. The check `unit-tclsh` runs these tests in tclsh 8.6. A test that differs there needs `-ztcl` or `-notclsh` with a reason.
- A test with `-ztcl` must differ in tclsh. When tclsh gives the same result, the check fails.
- A test does not see variables or procs of the test before it, unless it has `-interp same`.
- A test of the embedding API, of memory, of the JIT, or of code with no interpreter goes in Zig.

## How to run it

```sh
zig build tcl-tests                             # this folder
zig build test-bin                              # installs the test program, once
zig-out/bin/ztcl-tcl-tests tests/unit/lists.tcl # one file, with no build
tclsh8.6 tools/suite/unit-tclsh.tcl tests/unit  # the same tests in tclsh
```

`zig build test` runs this folder too.

## Read more

- [Tests in Tcl](../../docs/dev/tests-in-tcl.md): the format and the reasons for it
