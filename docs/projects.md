# Projects

`ztcl init` writes a new project: a folder with a project file, the code, the tests, and a README. A project keeps its logic apart from its start script, runs its tests with no capability, and lists the capabilities that it needs.

## Make a project

```sh
ztcl init foobar
ztcl init --library github.com/me/foobar
```

The first line writes a command-line tool in the folder `foobar`. The second writes a library in the folder `foobar`, with the import path `github.com/me/foobar`.

| Option | What it does |
|---|---|
| `NAME` or `PATH` | The project. The folder and the name are the last element. A name has only `a-z`, `0-9`, `-`, and `_`, and starts with a letter. A path is for a library. |
| `--library` | A library in place of a tool. |
| `--tcl 8.6` or `--tcl 9.1` | The Tcl release of the project. The default is 9.1 for a tool and 8.6 for a library, so that each user of a library can use it. |
| `--force` | Writes into a folder that is not empty. `init` never writes over a file, also with `--force`. |

`init` writes files only. It runs no script, starts no `git init`, and uses no network. It prints each file that it writes.

## A tool

```text
foobar/
  ztcl.project      the project file
  main.tcl          the start: it sources lib/ and has no logic
  lib/foobar.tcl    the logic, with no host access
  tests/foobar.test the tests of the logic
  README.md
  .gitignore
```

Run it from its folder. The start script finds its files with `[file dirname [info script]]`, which needs the capability `file`, and reads its arguments from `argv`, which `--tclsh` sets:

```sh
cd foobar
ztcl --allow file,channels --tclsh main.tcl you
```

```text
hello, you
```

## A library

```text
foobar/
  ztcl.project        the project file, with the import path
  foobar.tcl          the namespace foobar and its exported commands
  tests/foobar.test   the tests
  examples/hello.tcl  an example that uses the library
  docs/foobar.md      the reference of the commands
  README.md
  LICENSE             BSD-2-Clause, with the year and the owner to fill in
  .gitignore
```

Pick the license of the library before you publish it.

## The project file

`ztcl.project` is Tcl words: one `key value` pair on each line, with `#` comments. ztcl reads it with the parser of Tcl and runs no command, so a word with `$`, `[`, or a backslash out of braces is an error.

```tcl
format   1
kind     tool
name     foobar
version  0.1.0
tcl      9.1
main     main.tcl
files    {lib}
allow    {}
tests    tests
requires {}
```

| Key | Value |
|---|---|
| `format` | `1`. |
| `kind` | `tool`, `library`, or `app`. |
| `name` | The name of a tool or an app. |
| `path` | The import path of a library. |
| `version` | `MAJOR.MINOR.PATCH` of a tool or an app. |
| `tcl` | `8.6` or `9.1`. |
| `main` | The first script of a tool or an app. |
| `files` | The files and folders of the program. |
| `allow` | The capabilities of the program, with the names of `--allow`. |
| `tests` | The folder of the tests. |
| `requires` | The dependencies: an import path and its version. |

A key that ztcl does not know, a key given two times, and a key of another kind of project are errors with their line.

## The rules of a good project

1. The logic is apart from the start script. `lib/` has the model and the rules, and `main.tcl` connects the parts.
2. The tests need no capability.
3. The capabilities are in `allow`, and the template starts with none.
4. The program gets its code from its own files, never from the network at run time.
5. Paths come from `[file dirname [info script]]`, so the same code runs from the project folder and from a program of [`ztcl build`](build.md).
6. The logic uses no clock and no random number without a seed from the caller, so a test gives the same result each time.
7. A library has one namespace, exports its commands, and sets no global variable.

## Next

`ztcl run` and `ztcl test` from the project file come next, then the dependencies of `requires` and [`ztcl build`](build.md) from the project file.
