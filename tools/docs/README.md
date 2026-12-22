# Docs tools

The command reference, the docs site, the changelog, and the checks of the pages. `tools/refdoc.tcl`, `tools/doc-style.tcl`, and `tools/site-a11y.tcl` are also docs tools. They stay at the top of `tools/` because ztk has a copy of each one at that path.

The browser tests need Chromium and a built site. The site builds with Flight Manual (`site.tcl`).

## reference.tcl

The table of the command reference (`docs/reference/*.txt`). Other tools load it with `source`. The command table of the shell comes from the build: `tools/build/reftable.zig` writes it from `docs/reference/*.tcl` into the cache (ztcl#2365). `zig build reftable` installs a copy as `zig-out/share/ztcl/reference.txt`.

The start of the table:

```text
# Made by the build (tools/build/reftable.zig) from docs/reference/*.tcl. Do not edit.
== append
syn: append VARNAME ?VALUE ...?
does: Adds text to the end of the string in a variable.
ex: set s buy; append s " " milk => buy milk
```

## ports.tcl and ports-check.tcl

The ports of the examples of the command reference to C, Zig, Go, and Rust (ztcl#2047). `ports.tcl` writes, for each entry of `docs/reference/`, a program in each language that runs the examples of the entry through the API of the language and prints each result. It also writes one program of each language with every port, and the output that the programs must print. An entry that needs a flag of the `ztcl` program that the API does not have gets the reason in place of a port. `ports-check.tcl` builds and runs the programs: C with `cc`, Zig with `zig build ports`, Go with `go`, and Rust with `cargo`.

```sh
zig build install embed
zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl zig-out/ports
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/docs/ports-check.tcl zig-out/ports
```

The end of the output:

```text
ports-check: c: ok
ports-check: zig: ok
ports-check: go: ok
ports-check: rust: ok
```

## ref-coverage.tcl

Checks that the command reference has an entry for each registered command and for each subcommand of an ensemble. It exits with 1 when a name has no entry.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/ref-coverage.tcl zig-out/bin/ztcl
```

```text
822 commands and subcommands, none missing
```

## doc-coverage.tcl

Checks that each `ztcl::` command of `src/` has a page in `docs/modules/`.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/doc-coverage.tcl
```

```text
60 commands, 0 pending, 0 missing
```

## doc-examples.tcl

Runs the examples of the reference pages and of the module pages. `--shard I/N` runs one part of N, for CI.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/doc-examples.tcl RUNNER ?--shard I/N? ?--reference? docs/modules/NAME.md ...
```

Not run here: a full run lasts several minutes. It prints one line for each failed example and the counts at the end.

## mark-run.tcl

Marks the `tcl` blocks of the docs that a reader can run in the page. It runs each block with no comment line before it two times in RUNNER, with no capability, and puts `<!-- run -->` before each block with the same output both times, some output, and no error. A block that catches the error of a missing command or a capability gets no mark. `-n` changes no file, and `-v` gives the reason for each block with no mark. Check the marked blocks in `ztcl.wasm` after a run: a block that works only in the runner gets `<!-- run: native -->`.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/mark-run.tcl ?-n? ?-v? RUNNER ?FILE ...?
```

Not run here: it changes the pages. A run on all pages lasts about a minute.

## cli-doc.tcl

Writes `docs/cli.md`, the page of the `ztcl` program, from the help texts of the program. CI compares the output with the page.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/cli-doc.tcl zig-out/bin/ztcl > docs/cli.md
```

The start of the output:

```text
# The ztcl program

This page has each form of the command line of `ztcl`: the subcommands, and each flag of the `ztcl` program. ...
```

## wit-doc.tcl

Writes `docs/modules/wasm-device.md` from the WIT files of `wit/device/`. The page is not in git: `site.tcl` runs the tool (ztcl#2365).

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/wit-doc.tcl
```

```text
docs/modules/wasm-device.md is current
```

## changelog.tcl

Prints the entries of `changes/` in the order of their issue numbers. `--release` moves them into the section "Unreleased" of `CHANGELOG.md` and deletes their files.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl ?--release?
```

The start of the output:

```text
- **The empty path and the overwrite errors of `file` follow Tcl** (#244).
  - In the root folder the empty path names no file, as in Tcl and as in host mode: ...
```

## pdf-check.tcl

Checks the structure of PDF files from `ztcl::pdf`: the header, the cross-reference table, the trailer, the streams, the page tree, and the fonts. It also runs `qpdf --check` when qpdf is on the PATH.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/pdf-check.tcl FILE.pdf...
```

The output for the example of [docs/modules/pdf.md](../../docs/modules/pdf.md):

```text
hello.pdf: ok, 12 objects, 1 pages, 1 fonts, qpdf ok
```

## site.tcl

Builds the docs site with Flight Manual into OUT, and the book of the site as `OUT/ztcl.pdf` (with `site-pdf.tcl`).

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/site.tcl ?-fm DIR? ?-runner FILE? OUT
```

Not run here: it fetches Flight Manual and builds the wasm libraries, which lasts several minutes.

## sizes.tcl

Writes the raw size and the gzip size of each WebAssembly file of a folder, and of the `ztcl` program of a release, as JSON. `site.tcl` runs it, and the plugin of the site puts the sizes in the front page.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/sizes.tcl zig-out/lib zig-out/fm/sizes.json ?PROGRAM?
```

```text
{"ztcl.wasm": {"raw": 4311374, "gzip": 1494559}}
```

## site-pdf.tcl

Sets the user pages of the site as one book with `ztcl::typeset` and writes it as a PDF. `site.tcl` runs it. It prints the counts of the layout and fails when a line passes the margin.

```sh
ztcl --allow file,channels --tclsh tools/docs/site-pdf.tcl ROOT LIST OUT
```

Not run here: `site.tcl` runs it in each build of the site.

## serve-dir.tcl

Serves a folder on 127.0.0.1 until the process ends. The deploy uses it for the check of the top bar in Chromium and Firefox. Port 0 gives a free port, and the first line of the output is the URL.

```sh
zig-out/bin/ztcl --allow file,channels,socket,event --tclsh tools/docs/serve-dir.tcl site 8765
```

## The browser tests

Each test drives a headless Chromium through `ztcl::cdp` or `ztcl::browser`, and prints `ok` or `FAIL` for each check. The exit code is 1 when a check fails. Not run here: each test needs a built site or a wasm build, and a server.

| Tool | What it tests | Usage |
|---|---|---|
| `docs-live.tcl` | The live examples of the pages: each one runs in the page with no error. | `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/docs-live.tcl SITE CHROMIUM ?PAGE ...?` |
| `site-shell.tcl` | The shell of the site (`docs/site/shell.js`): keys, the live region, and the meter. | `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-shell.tcl chromium URL [shot.png]` |
| `site-helper.tcl` | A helper of a docs page (`docs/site/helper.js`) and its shell. | `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-helper.tcl chromium URL [shot.png]` |
| `site-course.tcl` | The shell of a lesson of the Learn course, also on a small screen. | `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-course.tcl chromium URL [shot.png]` |
| `site-rail.tcl` | The left rail on the pages of the command reference. | `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-rail.tcl BROWSER PROFILE-DIR BASE-URL` |
| `web-demos.tcl` | The demo pages of the Web APIs, with fake device APIs. Build with `zig build wasm-host` first. | `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/web-demos.tcl /usr/bin/chromium` |

The top of `site-helper.tcl` has the commands of the server for `site-helper.tcl` and `site-course.tcl`.
