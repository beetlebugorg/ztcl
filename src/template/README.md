# Templates

This folder is the module `ztcl::template`. It fills a text with values, in the style of Handlebars: `Hi {{name}}!` with the data `name Ann` gives `Hi Ann!`. It can render at once, make a command from a template, or write a file of plain Tcl procs that also runs in tclsh.

## How it works

`ztcl::template render {Hi {{name}}!} {name Ann}` goes this way:

1. `template.tcl` has the Tcl commands. `render` calls `compile`, which keeps each compiled template in a cache by its text.
2. `compile` calls the native command `_compile` in `render.zig`.
3. `parse.zig` finds the braces with one scan (`ac.zig`), makes a list of texts and tags, and then a tree of nodes.
4. `render.zig` turns the tree into a list of steps.
5. The command of the template calls `_run`, which does the steps and appends to one buffer. `esc.zig` escapes the value for HTML.

`ztcl::template build` goes another way after step 3. `gen.zig` writes a Tcl proc from the same tree. The procs need a few helpers from `rt.tcl`, which `-standalone` copies into the file.

## Where to look

| To change | Open |
|---|---|
| A command or an option | `template.tcl` |
| The template syntax or a syntax error | `parse.zig` |
| What `render` and `compile` print | `render.zig` |
| What a built file prints | `gen.zig` and `rt.tcl` |
| Which characters `{{x}}` escapes | `esc.zig` |
| How Zig code registers the module | `cmd.zig` |

## What to watch out for

- There are two back ends, `render.zig` and `gen.zig`. They must give the same text and the same errors. A change of a rule goes into both.
- Code in `rt.tcl` and code from `gen.zig` also runs in tclsh 8.6. Do not use a command of Tcl 9 or of ztcl there.
- A Tcl value has no type, so a dict and a list can look the same. The template says which one it reads: `{{#each x}}` walks a list, and `{{#each pairs x as |value key|}}` walks a dict.
- A value is false when it is empty, `0`, or `false`.
- The cache of `compile` has no limit on its size. A new template text for each call makes it grow.

## How to test it

Add a case to `tests/template/cases.txt`, then:

```sh
zig build
zig-out/bin/ztcl --allow file,channels,package --tclsh tests/template/run.tcl
./dev check run template
```

`run.tcl` runs each case with `render`, with `compile`, and through a built file. The check also runs the built file in tclsh 8.6 when the host has one.

## Read more

- [`ztcl::template`](../../docs/modules/template.md): the syntax and the commands
