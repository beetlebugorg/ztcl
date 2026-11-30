# {{Name}}

A command-line tool in Tcl, for [ztcl](https://beetlebug.org/ztcl/).

| Command | What it does |
|---|---|
| `ztcl run` | Runs the tool: `main.tcl`. |
| `ztcl test` | Runs the tests of `tests/`, with no capability. |
| `ztcl build` | Writes one program file of the tool into `build/`. |

| File | What it has |
|---|---|
| `ztcl.project` | The project file: the name, the files, the capabilities, and the dependencies. |
| `main.tcl` | The start of the tool. It sources `lib/` and has no logic. |
| `lib/{{name}}.tcl` | The logic, with no host access. |
| `tests/{{name}}.test` | The tests of the logic. |

The page [Projects](https://beetlebug.org/ztcl/projects/) has the rules of a good project.
