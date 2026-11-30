# {{Name}}

A library in Tcl for [ztcl](https://beetlebug.org/ztcl/), with the import path `{{path}}`.

```tcl
package require {{path}}
{{name}}::greet you
```

| Command | What it does |
|---|---|
| `ztcl test` | Runs the tests of `tests/`, with no capability. |
| `ztcl run examples/hello.tcl` | Runs the example. |

| File | What it has |
|---|---|
| `ztcl.project` | The project file: the import path, the names that it provides, its files, and its dependencies. |
| `{{name}}.tcl` | The library: the namespace `{{name}}` and its exported commands. |
| `tests/{{name}}.test` | The tests. |
| `examples/hello.tcl` | An example that uses the library. |
| `docs/{{name}}.md` | The reference of the commands. |
| `LICENSE` | BSD-2-Clause, with the year and the owner to fill in. Pick the license of the library before you publish it. |

The page [Projects](https://beetlebug.org/ztcl/projects/) has the rules of a good library.
