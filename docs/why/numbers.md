# The numbers of the why pages

`tools/bench/why-numbers.tcl` makes the tables of the pages of this folder. This page is for a contributor who runs it again. The site does not have it.

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock,env --tclsh tools/bench/why-numbers.tcl ?--ztcl PATH? ?--wasm FILE? ?--runs N? ?--write? ?--check? TABLE ...
```

| Table | Page | What it has |
|---|---|---|
| `onefile-size` | [Ship one file](one-file.md) | The bytes of a program that prints `hi`: `ztcl build`, `ztcl build --strip`, Go, Bun, and Deno. |
| `edge-start` | [Ship one file](one-file.md) | The time to the first byte, the time to the exit, and the peak memory of a run that prints `hi`. |
| `browser-size` | [Scripts in the browser](browser.md) | The bytes of `ztcl.wasm`. |
| `embed-interp` | [Embed a script language](embed.md) | The time and the memory of a fresh interpreter. |

`--write` puts each table in its page, between the lines `[//]: # (numbers TABLE)` and `[//]: # (end numbers)`. `--check` makes the sizes again and fails when a size of a page differs by more than 1 %. It checks no time.

Measure a released `ztcl` program, so that a reader gets the same bytes: `--ztcl PATH` names it, and `--wasm FILE` names the `ztcl.wasm` of the npm package. `ztcl build --strip` builds from the source of the checkout. Run the tables with times on a quiet computer: the last line of such a table has the load average.

A table has a row for another tool only when the tool is on the `PATH`, with the version that the tool prints. The script downloads no tool.
