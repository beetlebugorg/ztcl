# The table of the command reference

Each command or ensemble of the reference is a file `docs/reference/NAME.tcl` in the Tcl format of [reference-format.md](reference-format.md). The text format below, a file `docs/reference/AREA.txt` for each area, has no entry left; `tools/docs/reference.tcl` still reads it. The plugin of the site in Flight Manual (`tools/docs/site.tcl`) makes a page of each entry at `reference/NAME/`, the index at `reference/`, and `reference/api.json`. `tools/docs/doc-examples.tcl --reference` runs the examples, and `tools/docs/ref-coverage.tcl` checks that each registered command and each subcommand of an ensemble has an entry. The build makes the table of the shell from `docs/reference/*.tcl` with `tools/build/reftable.zig`: the synopsis, the subcommands, and the options, with the first sentence of each description. The table is not in git (ztcl#2365).

Each list of commands of the site has one order, which `nameorder` of `tools/docs/name-order.tcl` gives: the names compare with no case, and a name comes before a longer name that starts with it (`ztcl::wasm` before `ztcl::wasm::host`). The list from A to Z and the groups of `reference/`, the menu, the tables of subcommands, and the command tables of the module pages use it. An entry file keeps the order of its own subcommands, because its examples run in that order. The parts of the group Modules of `docs/site/fm/pages.fm` and the table of `docs/modules/README.md` are lists by hand: put a new module in its place. `tests/site.tcl` checks the order on the built site.

`refdoc.tcl convert` moves an entry of the text format to the Tcl format.

An entry starts with `== NAME`. Each other line is `key: value`. A line that starts with `#` is a comment.

| Key | Count | Value |
|---|---|---|
| `syn` | one or more | A synopsis. |
| `does` | one | What the command does and gives, in our own words. |
| `sub` | any | `SYNOPSIS \| TEXT`: one subcommand. |
| `opt` | any | `FLAG \| TEXT`: one option. |
| `ex` | any | `COMMAND => RESULT`, or `COMMAND` for no check. The examples of an entry run in one interpreter, in order. |
| `err` | any | `COMMAND \| MESSAGE`: an error and its exact message. |
| `cap` | at most one | The capability that the command needs. The page shows its examples as code. |
| `flags` | at most one | The flags of the `ztcl` program for the checks of an entry with `cap`, such as `--allow clock`. |
| `cost` | at most one | The compute cost when it is not one unit for the call. |
| `names` | any | Other command names that the page covers, such as `tsv::get`. |
| `page` | at most one | The full page of a `ztcl::` module, from `docs/`. |
| `diff` | any | A difference from Tcl 8.6. |
| `tcl` | at most one | The one Tcl release that has the command, such as `9.1`. The examples run with `--tcl 9.1`. A subcommand of one release only says so at the end of its `sub` text. |

Write each `does`, `sub`, and `opt` from the behavior of ztcl and its tests, with the rules of WRITING.md. The model of the reference is the documentation of Tcl ([docs/references/tcl.md](../references/tcl.md)), and no text comes from it.

## Commands in the docs

[WRITING.md](../../WRITING.md#commands-in-the-docs) has the form of each kind of command text on a page, the same for ztcl and ztk.
