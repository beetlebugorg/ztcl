# The dev tool

`./dev` (or `dev.cmd` on Windows) runs `tools/dev.tcl` with the runner of the tree, or with a tclsh 8.6 or later. It has the checks of the gate and of CI, the runs of the Tcl suite, and the panel. [docs/dev/dev-tool.md](../../docs/dev/dev-tool.md) describes it.

```sh
./dev help
./dev help check
```

```text
usage: ./dev COMMAND SUBCOMMAND ?OPTIONS?

  check     Run the checks of ztcl: the gate, CI, and a change.
  ci        The steps of CI: get ztk, get the history, publish a run.
  gui       Open the panel of the checks and the runs in a window.
  report    Draw the pictures and write the summary of a run.
  suite     Run the Tcl test suite on ztcl and print the counts.
```

## The files

| Path | What it has |
|---|---|
| `check.tcl` | `./dev check`: run, list, plan, and why. |
| `check/areas.tcl` | The areas of the checks and the paths of each area. A change of a file in the paths of an area runs the checks of that area. |
| `check/plan.tcl` | The plan of the job `plan` of CI: the areas, the jobs, and the builds that a change selects. |
| `check/api.tcl`, `check/run.tcl`, `check/changes.tcl` | The commands of a check, the run of the checks, and the areas of a change. |
| `checks/AREA.tcl` | The checks of each area. Each check calls the tools of `tools/` with their flags. |
| `suite.tcl`, `suite/` | `./dev suite`: the runs of the Tcl suite and the pages of the results. |
| `ci.tcl` | `./dev ci`: the steps of CI around `./dev check`. |
| `lander.tcl`, `lander/` | `./dev lander`: the fast lander of the `land/*` branches, its checks, and the settings of the host. |
| `gate.tcl` | `./dev gate`: the gate of main, its steps, and the freeze of the lander. |
| `queue.tcl` | `./dev queue`: the queue of each worker, as data in the work folder of the lander. |
| `coord.tcl` | `./dev coord`: the rules of the coordinator for each event, and the tools of a coordinator agent. |
| `sep.tcl` | `./dev sep`: the distance of the branches in flight by the functions that they change, the pairs below the separation minimum, and an order to land (ztcl#2497). |
| `gui.tcl`, `panel/` | `./dev gui`: the panel of the checks in a ztk window. |
| `report.tcl`, `shot.tcl` | `./dev report` and the pictures of the browser tests. |
| `lib/` | The shared code of the dev tool: paths, events, and the base commands. |

## Common commands

```sh
./dev check list                       # each check with its area
./dev check run ref-coverage doc-style # two checks
./dev check run -changed origin/main   # the checks of the changed areas
./dev check why tools/jit/jit-diff.tcl # the areas of a file, and why
./dev suite run                        # the 37 core files of core-8-6-16
```

`./dev check why tools/jit/jit-diff.tcl` prints:

```text
core     glob tools/jit/*.tcl
docs     glob tools/jit/*.tcl
jit      glob tools/jit/jit-*
```

A run prints one line for each check, and the last line has the counts:

```text
ok    ref-coverage     4 s
ok    doc-coverage     7 s
ok    refdoc-lint      4 s
check: 3 ok, 0 failed, 0 skipped
```
