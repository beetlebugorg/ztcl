# The dev tool

This page is the plan for the one tool of the developers of ztcl. It replaces
the 244 files of `tools/` (sh, Python, Tcl, Zig, and Node) and the 38 rows of
commands in AGENTS.md.

## The goals

- One command to remember: `./dev`. `./dev help` lists each command with one
  line.
- One language: Tcl. A Zig program stays only when the build compiles it. A
  Node script stays only when Node or a browser is the thing under test.
- The same command runs on a laptop, in the gate, and in CI. CI calls
  `./dev ci JOB`, so a red job is one command that a person can run.
- A reader finds the code of a command in one place: `./dev suite` is in
  `tools/dev/suite.tcl`, in the proc `suite`.

## The layout

```
dev                  The entry on Linux and macOS (sh, 20 lines).
dev.cmd              The entry on Windows.
tools/
  dev.tcl            Reads the table of commands, runs one, prints the help.
  dev/
    lib.tcl          The shared procs: run, log, the memory cap, the jobs.
    build.tcl        dev build   [debug|release|suite|wasm|all]
    test.tcl         dev test    [unit|examples|web|site|all]
    suite.tcl        dev suite   [FILE...] [-jit] [-all] [-j N]
    diff.tcl         dev diff    [tclsh|jit|aot]: compare two engines
    bench.tcl        dev bench   [SCRIPT...] [-tclsh PATH]
    docs.tcl         dev docs    [build|check|serve|ref]
    gen.tcl          dev gen     [TABLE]: make a generated source file again
    ci.tcl           dev ci      [select|JOB]: the jobs of CI and their paths
    gate.tcl         dev gate    [-only A,B]: each check before a merge
    release.tcl      dev release [version|notes|tag]
  data/              The tables: .tsv, .webidl, the keys, modmap.areas.
  zig/               The Zig programs that build.zig compiles.
tests/web/           The Node scripts that drive Node or Chromium.
```

## The rules for each file

1. A file of `tools/dev/` gives one command. A proc of the file gives one
   subcommand, with the same name.
2. The file starts with the `#` header of rule 8 of AGENTS.md: what the
   command does, its subcommands, and an example of each.
3. Each command proc starts with a table of its options: name, default, and
   one line of help. `dev.tcl` makes the help text and the parse of the
   options from that table. No file parses its own arguments.
4. A command prints one line for each step, and a last line with the result.
   The full output of a step goes to a log in `.dev/logs/`, and the line
   names the log.
5. A file has at most 300 lines. A longer command splits into a folder
   `tools/dev/NAME/`.
6. Each step that runs a program goes through `run` of `lib.tcl`. It sets the
   memory cap, the time limit, and the log. No file calls `exec` directly.
7. `dev.tcl` runs with `zig-out/bin/ztcl` if it exists, else with `tclsh`
   8.6 or later. The `dev` entry builds the runner first only when neither
   exists.

## The steps

Each step is one pull request. After each step, the old commands still work,
or AGENTS.md changes in the same pull request.

1. Delete the tools that nothing runs (ztcl#1650).
2. Add `dev`, `dev.tcl`, `lib.tcl`, and `ci.tcl`, with the port of
   `ci-paths.py`. CI calls `./dev ci select`.
3. Move `suite`, `test`, `build`, and `gate`, the commands of each day.
   Delete `suite.sh`, `gate.tcl`, and `ci-steps.tcl`.
4. Move `diff`, `bench`, `docs`, `gen`, and `release`. Delete the Python
   tools.
5. Merge the 12 workflows into three: `ci.yml` (pull requests and main),
   `release.yml` (tags), and `nightly.yml` (the schedule). Each job of a
   workflow is one call of `./dev ci JOB`.
6. Move the Zig programs to `tools/zig/`, the tables to `tools/data/`, and
   the Node scripts to `tests/web/`. AGENTS.md gets one short table.

The VM images (`tools/vm-guest/`, `tools/vm-image-verify/`) and the corpus of
C packages (`tools/cext-spike/`) are their own products. They move to
`tools/vm/` and `tools/cext/` with no change in step 6.
