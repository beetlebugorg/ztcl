# The dev tool

This page is the plan for the one tool of the developers of ztcl: `./dev`
(`dev.cmd` on Windows). It replaces the 244 files of `tools/` (sh, Python,
Tcl, Zig, and Node), the gate script, the table of CI steps, and the 38 rows
of commands in AGENTS.md.

## The problem

Each check lived in two places: the gate ran it on our machines, and CI ran
it from YAML. A third file, `docs/dev/ci-steps.tsv`, kept the two in step,
and a fourth, the table of `tools/ci-paths.py`, chose the jobs of CI from the
changed files. A change to one check touched four files in three languages.

## The model

One table, `tools/dev/check/table.tcl`, has each check of ztcl:

- the name, and the command (one shell command, which passes with exit 0)
- the area: a group of checks with the paths that they test
- what the machine must have (`-needs`), and the checks whose output it
  reads (`-uses`)

The rest comes from the table:

| Who | Command |
|---|---|
| The gate before a merge | `./dev check run` |
| A developer after a change | `./dev check run -changed origin/main` |
| One check | `./dev check run unit` |
| A CI job | `./dev check run -area NAME -changed BASE` |
| Why a file runs an area | `./dev check why src/vm.zig` |

## The panel

`./dev` with no arguments on a terminal opens the panel: the `ztcl top` of
our work. It shows the checks, the tests, the builds, and the tools of the
tree, runs them, and shows each run live. `./dev gui` shows the same panel
in a ztk window. With no terminal, `./dev` prints the help; `./dev panel
--once` prints one table, and `--json` the data.

| Part | Description |
|---|---|
| Top band | The branch, the head, the areas that the branch changes since `origin/main`, and the run: a meter, the time so far, and the time left from the times of past runs. |
| 1 Checks | A tree of the areas and their checks. Each row has the mark of its state, the last result, the time, and a trend of the times of the last runs. |
| 2 History | The past runs, the newest first: when, what, the result, and the time. Enter opens a run. |
| 3 Commands | Each command of the dev tool with its subcommands. Enter runs one, and asks for its arguments. |
| 4 Log | The log of the row at the cursor. It follows the end of the log while the task runs. |

The keys are the keys of `ztcl top` (arrows and vim keys, `/` search, `f`
filter, `?` help, the mouse), and these:

| Key | Description |
|---|---|
| `space` | Mark or unmark the row at the cursor. |
| `r` | Run the marked rows, or the row at the cursor. |
| `a` | Run each check. |
| `c` | Run the checks of the changed areas. |
| `F` | Run the checks that failed in the last run again. |
| `x` | Stop the run. |

The panel and the GUI do not run tasks themselves. They start `./dev check
run` as a child, and they read the events of the run (`.dev/runs/ID/
events.tsv`, `tools/dev/lib/events.tcl`) as they come. So a run in a
terminal shows in the GUI too, and the log of a run stays after it.

## The layout

```
dev, dev.cmd         The entries. They run tools/dev.tcl.
tools/
  dev.tcl            The frame: loads the files, parses the options, prints the help.
  dev/
    lib/             The shared procs: base.tcl (files, git, run), paths.tcl
                     (the graph of imports and the globs).
    check.tcl        ./dev check: run, list, why, select.
    check/table.tcl  The areas and the checks.
    check/run.tcl    The run of one check: needs, time limit, result line.
    suite.tcl        ./dev suite run: the Tcl test suite.
```

## The rules for each file

1. A file `tools/dev/NAME.tcl` gives one command. A part of a command that
   is long goes in a folder `tools/dev/NAME/`.
2. The file starts with the `#` header of rule 8 of AGENTS.md: what the
   command does, and an example of each subcommand.
3. Each subcommand declares a line of help and a table of options. The frame
   makes the help and the parse from the table. No file parses its own
   arguments.
4. A file has at most 300 lines.
5. A Python tool that needs a change is rewritten in Tcl first.

## The steps

1. Delete the tools that nothing runs (#1650, merged).
2. The frame, `./dev suite`, and `./dev check`, with the one table. Delete
   `gate.tcl`, `ci-steps.tcl`, `ci-steps.tsv`, `ci-paths.py`, and `suite.sh`.
3. CI: each job of `ci.yml` runs `./dev check run -area NAME -changed BASE`
   in place of its own steps. The 12 workflows become three: `ci.yml`
   (pull requests and main), `release.yml` (tags), and `nightly.yml` (the
   schedule).
4. Rewrite the Python tools in Tcl (`./dev docs`, `./dev bench`), and
   delete each tool that no check, workflow, or page uses.
5. Sort what stays: the Zig programs of the build to `tools/zig/`, the tables
   to `tools/data/`, and the Node scripts to `tests/web/`.
