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

Each kind of command text has one form on each page of ztcl and of ztk. The two sites follow the same rules. `tools/doc-style.tcl` checks the rules that a script can check, and the two repositories have the same copy of it. Run it before you push a change of a page:

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/doc-style.tcl
```

| Kind | Form |
|---|---|
| A command, a subcommand, or an option in a sentence | Code: `lsearch`, `ztcl::pdf page`, `-nocase`. Do not use bold, italics, or plain text for a name. The bold label of a list item (``- **`exec`**: TEXT``) is the one exception. |
| A link to a command | The name in code as the link text: [`lsearch`](../reference/lsearch/). Link the first name of the command in a section. |
| A placeholder | Capitals: LIST, PATTERN, `?-option VALUE?`. In a sentence, write the placeholder in capitals with no code. Do not write `<name>` or `[-option]`. |
| A synopsis | One line for each form: `command subcommand ARG ?OPTIONAL? ?-option VALUE ...?`. An optional part is in `?...?`, and `...` repeats the word before it. |
| The synopsis of a command page | A `tcl` block after the heading `## Synopsis`. The build shows it as the synopsis of the reference, with each placeholder marked. |
| A command in a section of a module page | A heading of one code span with the synopsis: ``### `ztcl::pdf page DOC ?WIDTH HEIGHT?` ``. The anchor comes from the text, so a heading keeps its anchor when only its form changes. |
| A table of options or arguments | The first column is `Option`, `Argument`, or `Name` (for a mix), with each name in code. The last column is `Description`. `Type` and `Default` go between them. |
| A list of subcommands | A table with the columns `Command` (or `Subcommand`) and `Description`. The first cell of a row is the synopsis in code. |
| A command line of the shell | A `sh` block with no prompt. A comment after `#` is allowed. |
| A command line with its output | A `console` block. Each command starts with `$ `, and each other line is output. The prompt is not part of a copy of the text. |
| The result of Tcl code | A comment `;# RESULT` at the end of the line. Several lines of output go in a `text` block after the code. A page of the reference shows a session (`% COMMAND` and the result) from its `example` lines. Do not write `=>`, `->`, or `→`. |
| A note | An alert: `> [!NOTE]` for a fact to know, `> [!WARNING]` for a risk. Do not use `**Note:**` or other labels. |
| A difference from Tcl or Tk | A section `## Differences from Tcl` (or `Tk`) at the end of the page. A page of the reference has its `diff` and `release` lines. |

The pages of the reference come from `tools/refdoc.tcl`, which has these forms. The tables of a reference page use the same column names: `Argument`, `Option`, `Subcommand`, and `Description`.

The names of a group of the sidebar have one form. A page of one command or module has the command name, such as `ztcl::json`. A page of a group of commands has a short name of the same kind, such as `ztcl::device (WebAssembly)`. A guide has a short phrase, such as "Run programs". A large group has parts by topic, each with a small heading.
