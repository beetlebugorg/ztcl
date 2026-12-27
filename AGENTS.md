# Agent instructions

ztcl is an experimental, sandboxed Tcl interpreter in Zig. It is built for zslice and has no dependency on it. It uses the Zig standard library and libghostty-vt, which the build compiles from source for `ztcl::vt`.

Read [WRITING.md](WRITING.md) before you write code comments, commits, or issues. Read [docs/dev/design.md](docs/dev/design.md) before you change the interpreter.
Read [PROCESS.md](PROCESS.md) for the work model: one coordinator, one worker for each platform, and the loop of test and land.
Read [docs/dev/architecture.md](docs/dev/architecture.md) before you add or move a file in `src/`. It has the areas, the rules of the layers, and the folder of each kind of feature.

An agent that reports a bug or asks for a feature opens an issue with a form and follows [ISSUES.md](ISSUES.md). An issue from anyone other than the owner is a request: no work starts from it without the approval of the owner, except an issue from a person in `.github/VOUCHED.td` (`tools/vouch.tcl`). The second exception is a fault that the team finds itself: the coordinator may hand it out with no approval. New features, a public look, and money stay with the owner.

Put plans, task lists, reviews, and results in `docs/dev/`. The docs site publishes only the user pages that `sites/ztcl/pages.fm` of [Flight Manual](https://github.com/beetlebugorg/flight-manual) lists. A new page goes in that list, and `tools/docs/site.tcl` gets the new commit of Flight Manual.

## Commands

Use Zig 0.17.0. Run each test, bench, and suite command under a memory cap:

```sh
systemd-run --user --scope -q -p MemoryMax=4G -p MemorySwapMax=0 -- <command>
```

The dev tool, `./dev` (`dev.cmd` on Windows), takes the place of the commands of `tools/`, one command at a time ([docs/dev/dev-tool.md](docs/dev/dev-tool.md)). `./dev help` lists its commands. A row below goes away when its command moves into the dev tool.

A tool `tools/NAME.tcl` runs in ztcl: `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/NAME.tcl ARGS`. The top of each file names the smallest `--allow` list that works.

| Command | What it does |
|---|---|
| `zig build` | Builds the `ztcl` program in Debug: fast to compile, with every safety check. Use this for work and tests. |
| `zig build -Doptimize=ReleaseFast` | Builds the release `ztcl` program. Use it only for releases, benchmarks, and size numbers. |
| `zig build -Dcext=true` | Builds the Debug `ztcl` program with the C API. The Tcl 9.1 suite and jit-diff use this one program. No check compiles a program of its own. |
| `zig build test` | Runs the unit tests. |
| `./dev loop run ARG ...`, `./dev loop test [TEXT ...]`, `./dev loop wait` | On x86-64 Linux: a build that stays up, for the loop of edit and test. `run` and `test` wait for the build of the last edit. `test` takes texts of test names and needs no new compile for them. `./dev loop help` has the rest. Not for a landing, a benchmark, or a release. |
| `zig build run -- script.tcl` | Runs a script. |
| `zig build bench` | Runs the benchmarks of the point procs and of the metrics core. `zig build metrics-bench` runs the second one alone. |
| `zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl --tclsh tclsh` | Compares the scripts in `bench/` with a tclsh. `--tclsh NAME=PATH`, given more than once, adds a column for each release. A time counts only when the output of ztcl equals the output of the tclsh. |
| `zig build libztcl-all` | Builds libztcl of each Tcl C API level (8.6, 9.0, 9.1) into `tcl8.6/`, `tcl9.0/`, and `tcl9.1/` of the prefix. `tools/libztcl/levels.tcl PREFIX` runs a C program on each. |
| `zig build wasm` | Builds the WebAssembly library. |
| `node tests/web/wasm-web.mjs zig-out/lib/ztcl.wasm` | Tests `web/ztcl.mjs` and the Node.js example. |
| `zig build bindgen` | Writes `include/ztcl.h` and the Go and Rust bindings from the model of the C API (`src/api/ztcl.zig`) with the templates of `tools/bindgen/templates/`. The files are not in git. `zig build embed` installs the header, and `tools/release/tag.tcl` puts the files in the commit of a tag. |
| `zig build api-dump` | Writes `zig-out/api/ztcl-capi.tsv`: each export of the C API of ztcl with its C signature and its core function. `zig build test-capi` runs the tests of the C API. |
| `zig build webidl` | Writes `web/webidl-table.mjs` from the Web IDL files of `tools/wasm/webidl/idl/`. The file is not in git. `zig build wasm-host` writes it too. |
| `node tests/web/web-api.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm` | Tests the commands `web::` of `ztcl-host.wasm` with a fake `navigator.serial`. |
| `node tests/web/web-groups.mjs zig-out/lib/ztcl-host.wasm` | Tests the Tcl wrappers of the groups of `web::` (`src/web/`) and the demo scripts of the playground with fake device APIs. |
| `zig-out/bin/ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/web-demos.tcl /usr/bin/chromium` | Runs the demo pages of the Web APIs (`docs/site/playground/`) in a headless Chromium with fake device APIs. Build with `zig build wasm-host` first. |
| `zig build wasm-shell` | Builds `zig-out/lib/ztcl-shell.wasm`: the library with the shell, for the site. |
| `zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-shell.tcl zig-out/lib/ztcl-shell.wasm` | Tests that shell through `web/ztcl-shell.mjs`. |
| `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-shell.tcl chromium URL` | Tests the shell of a page of the built site in a headless Chromium. |
| `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-helper.tcl chromium URL` | Tests the helpers of a page of the built site and their shell in a headless Chromium. The server needs the site at `/ztcl/` and a ztk web build at `/ztk/play/`; the top of the file has the commands. |
| `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-course.tcl chromium URL` | Tests the shell of a lesson of the Learn course in a headless Chromium: the Run links, the scroll position, the saved commands, and the sheet on a small screen. |
| `ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-rail.tcl chromium PROFILE URL` | Tests the left rail of the built site on the pages of the command reference in a headless Chromium: the group stays open, the current command is marked and in view, and the open groups stay open from page to page. URL is the root of the site. PROFILE is not used: `ztcl::cdp` makes its own profile folder. |
| `python3 -I tools/ref-coverage.py zig-out/bin/ztcl` | Checks that each registered command and each subcommand of an ensemble has an entry in the command reference (`docs/reference/`, format in `docs/dev/reference.md`). |
| `zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl OUT` then `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/docs/ports-check.tcl OUT` | Writes the examples of the command reference as programs in C, Zig, Go, and Rust, then builds and runs them and compares their output with the reference. Build with `zig build install embed` first. |
| `./dev check run doc-examples` | Runs the examples of the command reference and of each page that has a mark for it (`<!-- run -->`, `<!-- console -->`: `tools/docs/doc-examples.tcl`). |
| `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/debug-examples.tcl [ztcl]` | Runs the examples of the debugging pages (`examples/debug/`, `docs/debug/`) and checks the lines that the pages show. |
| `./dev check run -strict help tclsh-names stderr` | Checks `--help`, `-h`, and an unknown flag of each subcommand; the names `tclsh`, `tclsh9.1`, and `tclsh8.6` of the `ztcl` program; and `puts stderr`. `./dev check list` gives each check. |
| `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/cli-doc.tcl zig-out/bin/ztcl` | Prints the page of the `ztcl` program from its help texts. The docs build writes it as `docs/cli.md`, which is not in git. |
| `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/site.tcl [-fm DIR] OUT` | Builds the docs site into OUT with Flight Manual at the commit of `tools/docs/site.tcl`, and the book `ztcl.pdf`. `-fm DIR` uses a checkout of Flight Manual. Build with `zig build install wasm wasm-threads wasm-shell wasm-host` first. |
| `zig-out/bin/ztcl --allow file,channels,exec,env,socket,package,clock,event --tclsh tests/site.tcl [site folder]` | Checks that no page of the built site shows a comment line of the Markdown, such as `<!-- run -->`, as text. Then it checks the theme, the contrast, and the fonts of the pages in a headless Chromium. |
| `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/usecases.tcl` | Runs the examples of the use-case pages (`examples/usecases/`) and checks their output. |
| `tclsh tools/bloat.tcl deps` | Checks the packages of `build.zig.zon`, their licenses, and the C files in git against `ci/bloat.txt`. `libs FILE...` checks the dynamic libraries of a program, `size VERSION FILE...` the budgets of the files of a release, and `start debug FILE` the user instructions of the start. The check `bloat` runs it ([docs/dev/testing.md](docs/dev/testing.md#dependencies-sizes-and-the-start)). |
| `./dev suite run` | Runs the 37 core files of the Tcl 9.1 test suite (`core-9-1-0`) with `zig-out/bin/ztcl --test-commands`. `-all -j 0` runs all files, one for each core. `-jit` runs them with the JIT at threshold 0. `-tag core-8-6-16` runs the suite of Tcl 8.6. `./dev help suite` gives the options. |
| `tools/jit/jit-diff.tcl` | Compares the JIT with the interpreter on the test scripts, with the Debug `ztcl` program of `zig build -Dcext=true`. |
| `tools/jit/aot-check.tcl` | Compares the tier 1 code of the AOT target (`src/jit/aot.zig`) with the code of the JIT on `tests/jit/`, and checks that two runs give the same code. |
| `tools/jit/aot-build.tcl [--keep] [ztcl]` | Builds each script of `tests/jit/` with `ztcl build --aot` and compares its output with a build with no AOT code, and with a build with a changed layout record. Build the `ztcl` program with `-Daot-region -Doptimize=ReleaseSafe` first. On macOS it also checks with vmmap that a program has no writable and executable page. It removes its temp folder of about 1 GB at the end; `--keep` keeps it. |
| `node tests/web/wasm-point.mjs zig-out/lib/ztcl-simd.wasm` | Compares the point procs of the wasm library with the native `Program.run`. Build with `zig build wasm-simd point-rt` first. |
| `node tests/web/point-wasm-bench.mjs --check` | Compares the speed of compiled point procs with the native `Program.run`. Build with `zig build point-rt` first. |
| `tools/bench/jit-perf.tcl --check off` | Checks that the interpreter did not slow down. |
| `./dev start N -name WHAT-CHANGES ?-kind KIND?` | Starts the work on issue N: prints the branches `KIND/N-*` and `park/N-*` of origin, each branch `land/*`, `wip/*`, or `wrapup/*` with a commit that names `#N`, and the last 3 comments of the issue. Makes the worktree from the newest branch `KIND/N-*` or `park/N-*` as it is, else the new branch `KIND/N-WHAT-CHANGES` (`fix` by default) from origin/main, on the shared Zig cache. |
| `./dev land REF` | The only way to main. Merges a local branch, a commit, or a pushed branch `land/NAME` into origin/main, runs `./dev check run -changed origin/main -land`, and lets GitHub make and sign the merge. Each commit stays as its author signed it. It comments on each issue of the commits. `-watch` lands each pushed branch `land/NAME` of origin. `./dev land -dry` runs the same checks on the current branch: run it before a push. |
| `./dev check run` | Runs each check of `tools/dev/check/table.tcl`: the gate before a land. `-changed origin/main` runs only the checks of the areas that a branch changes. `./dev check list` gives the checks, and `./dev check why FILE` gives the areas of a file. |
| `zig run tools/build/modmap.zig` | Prints the module map of `src/`: the imports, the importers, and the tests of each file, the cycles, and the layering breaks (`docs/dev/architecture.md`). |

## Rules

1. Run `zig build test` before each commit. The tests must pass.
2. Run the suite before a change to the interpreter is done. The suite is the Tcl 9.1 suite (`core-9-1-0`) on the Debug `ztcl` program of `zig build -Dcext=true`. The pass count of a file must not drop. The total is 12,942 for the 37 core files, and 47,328 for all 176 files. Use `./dev suite run -all -j 0` for all files. The pass count of each file is a floor in `docs/dev/suite-counts-9.tsv`. Only the nightly job changes the floors and the pages of the results, with `./dev suite pages -run`, and a floor only goes up. A change does not edit these files. The suite of Tcl 8.6 (`-tag core-8-6-16`) is an option only: no check runs it.
3. The default interpreter, the library default, and the wasm build have no command that reaches the host: no files, sockets, processes, timers, or environment. `puts` goes to the embedder callback. The one exception is `clock`: it is on by default, with the time of the host, and an embedder turns it off (`Interp.deny`, `ztcl --deny clock`). These optional capabilities are off by default, and only an embedder can turn them on: `package`, `interp`, channels, `file`, `socket`, `exec`, `env`, `sqlite`, `launch` (`ztcl::open`), `cext` (`load` of C packages, in a build with `-Dcext`), `registry` (`ztcl::win::registry`), `meter` (`ztcl::meter`), `tui` (`tui::`), `linux` (`ztcl::linux::*`), `screen` (`ztcl::screen`), and the event loop (`after`, `vwait`, `update`, `fileevent`). A test proves that each one is absent by default. A build with modules has a small `package` by default: it loads only the built-in modules of `src/modules.zig` from memory, and the full `package` command stays the capability. `file` and channels stay inside one root folder from the embedder, or use the real paths of the host in the host mode that an embedder turns on with `fsroot.setHost`. The `ztcl` and `ztk` programs use host mode by default, as tclsh does, and the root folder with `--root DIR`. A `ztcl` program with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` turns on the capabilities of tclsh (the check `tclsh-names`); that name is no sandbox, and the name `ztcl` stays as before. `socket` follows the network policy of the embedder: `loopback` (the default), an allowlist of hosts, address ranges, and ports, or `any`. `sys.resolve` is the only name lookup, and the policy check runs on each resolved address, on the address of each connection, and on each peer of a server. The tests and the suite stay offline: they use only addresses of the local machine. A child interp never has more capabilities than its parent. `exec` is its own capability, and `file` does not turn it on. A process of `exec` is outside the root folder and outside each limit, so `exec` gives a script the full power of the user. Do not describe `exec` as sandboxed. zslice never turns it on.
4. With `clock` off and no capability on, output depends only on the script, the seed, and the embedder inputs. The seed of `rand()` is random: it comes from the host entropy, with no capability. Only `ztcl --seed N` (for tests) and `tape` replay fix it.
5. Keep the limits: the compute limit (in compute units), memory, nesting, and native stack. A script must not crash the host.
6. Keep the fast path and the slow path of a point proc equal, bit for bit.
7. Add no dependency. The approved dependencies are libghostty-vt at the tag of `build.zig.zon`, built with `-Dsimd=false` and linked statically, and the amalgamation of SQLite (public domain) at the version and hash of `build.zig.zon`, compiled from source in a build with `-Dmod-sqlite=true` (ztcl#1218). Copy no code from a project with a copyleft license. Tcl has the Tcl/Tk license (BSD style, `licenses/tcl-license.txt`), so code can follow the C source of Tcl: read the function of Tcl at the `core-` tag, and write the same rules in the structure and the style of ztcl, with a comment that names the file and the function of Tcl. Do not translate the C code line by line. The public headers of Tcl 8.6.16 in `packaging/libztcl/include/` are copies, which the kit of libztcl installs with no change. Credit each source in `docs/references/`. `ci/bloat.txt` lists the approved dependencies, and the check `bloat` fails for one that is not there.
8. Start each source file with a `//!` comment that explains its algorithm, the line `Copyright (c) 2026 Jeremy Collins`, and an SPDX line for BSD-2-Clause after it. The check `copyright` (`tools/copyright.tcl`) finds a header without the copyright line.
9. Stop only your own processes, by PID.
10. The JIT and the interpreter must agree: the same output, errors, compute units, and memory count for each script. Run `tools/jit/jit-diff.tcl` and `./dev suite run -jit` after a change to `src/vm.zig` or `src/jit/`.

## Hooks and agents of Claude Code

`.claude/settings.json` runs `tools/claude/guard` before each Bash call of Claude Code, and at the start of a session. The guard denies a call that breaks a rule: attribution text, a push to main, a force push without a lease, a pull request (`gh pr create`, `gh pr merge`), and an issue outside beetlebugorg. An agent lands its own work with `./dev land`.

Two agents of `.claude/agents/` save tokens. `scout` (Haiku) finds code and reads long output. `drafter` (Sonnet) writes the first code of a well-specified fix in a worktree. The session reviews, tests, and lands.

## Token use

Use as few tokens as the work permits. These rules apply to your thoughts, to the messages between agents and sessions, and to the tool calls. They do not apply to the text that a person reads: commits, PRs, issues, docs, and the report to the user follow WRITING.md.

Thoughts and messages between agents:

- Write in short form: symbols, issue numbers, paths, and key words. Write no full sentences, no greeting, and no summary of what the reader knows.
- State a decision one time. Do not list the options that you do not use.
- A message to an agent has the goal, the scope, the rules that differ from this file, and the form of the report. Point to a file or an issue. Do not copy its text.
- An agent reports one line for each item: the issue, the commit, the state. It reports at the end, or when it cannot continue.

Tool calls:

- Put the commands that do not depend on each other in one call.
- Limit each output: `grep -n` with a pattern, `sed -n A,Bp`, `head`, `tail`, `--json` with `-q`. Do not print a full file or a full log.
- Read only the part of a file that the change needs. Do not read a file again after an edit.
- Send a long build, test, or suite to the background with its output in a log file. Read only the last lines of the log.
- Edit with one script for each change. Build and test in the same call.
- Use one worktree for each branch, so that tests of one branch run while you edit the next branch.

`ztcl code` (the module `ztcl::code`, [docs/modules/code.md](docs/modules/code.md)) has tools with short output. Build the `ztcl` program with `zig build`, and use `zig-out/bin/ztcl code` in place of `grep`, `cat`, `sed`, and a direct run of a long command:

- Search and read: `ztcl code 'grep TEXT src -glob *.zig'`, `ztcl code def NAME`, `ztcl code outline FILE`, `ztcl code show FILE NAME` (the lines of one definition) or `ztcl code show FILE A-B`.
- Edit: `ztcl code replace FILE OLD NEW`, `ztcl code edit FILE {OLD NEW OLD NEW}`, `ztcl code lines FILE A B TEXT`. Each change prints one line.
- Run: `ztcl code run zig build test` gives the error lines and the tail, and keeps the full output in `.git/ztcl-code/run-N.log`. `ztcl code 'run -ask "QUESTION" {COMMAND}'` gives the answer of a cheaper model about the output.
- Put several commands in one script: `ztcl code 'def NAME` + newline + `show FILE NAME'`.

`ztcl code` has `exec`. Use it only on your own tree.

`.mcp.json` gives an agent the tools of `ztcl debug --mcp` ([docs/debugging.md](docs/debugging.md)): `ztcl_run`, `ztcl_explain`, `ztcl_records`, `ztcl_eval`, `ztcl_disasm`, and `ztcl_browse`. `ztcl_browse` needs more capabilities ([docs/debug/mcp.md](docs/debug/mcp.md)). The server needs `ztcl` 1.0.0-beta.2 or later on the PATH, for example from the Homebrew tap.

Work:

- Reproduce a bug with the smallest script before you read the code.
- For a difference from tclsh, generate many inputs, run them in tclsh and in ztcl, and diff the outputs. Fix until the diff is empty.
- Do not start an agent for work of a few tool calls. Start an agent for a set of issues that does not depend on your work.
- Tell the user only the result, the open decisions, and the failures.

## Generated files

A file that a tool makes is not in git. The build makes the command table of the shell (`tools/build/reftable.zig`) and the WASI 0.3 bindings (witgen), and `zig build embed` makes `include/ztcl.h`. The docs build (`tools/docs/site.tcl`) makes `docs/cli.md`, `docs/modules/wasm-device.md`, the screens of `docs/images/observe/`, and the command tables of the module pages. `zig build wasm-host` makes `web/webidl-table.mjs`. The tag of a release has the Go and Rust files of the bindings (`tools/release/tag.tcl`). Do not commit these files, and do not add a check that compares a file with the output of its tool. The files that stay in git are in [docs/dev/generated.md](docs/dev/generated.md), with the reason for each.

## Modules

A new `ztcl::` command goes in with its page in `docs/modules/` and a row in `docs/modules/README.md`, in the same commit. Each new command, and each new subcommand of an ensemble, goes in with its entry in `docs/reference/`.

## Commits and lands

- Follow the commit rules in WRITING.md.
- End each commit message with the line `Agent: NAME (ROLE)`, such as `Agent: Drew (architect)`, for the agent that made the change. End each issue, pull request, and comment of an agent with `— NAME, ROLE`. Never name an AI model or its maker, and add no session links. The author of a commit is the agent that made it. The owner, Jeremy Collins, is the co-author of each commit and never the author: the setup of the agent adds that line, so do not type it. No tool is a co-author.
- Start each issue with `./dev start N -name WHAT-CHANGES`. Continue the work on origin, never redo it. A branch is named `KIND/NUMBER-WHAT-CHANGES`: the kind `fix`, `feature`, `speed`, `docs`, or `tool`, the number of the issue, and three to six words that say what changes, with no name of an agent and no counter at the end. A second try goes on in the same branch. Push unfinished work to it with a note on the issue. To land, push the same commits as `land/KIND-NUMBER-WHAT-CHANGES`. Branches with older names keep them until they land.
- Open no pull request. Work on a branch in a worktree. Sign each commit with your own key: a commit with no valid signature does not land. Never rebase a commit of another agent, as that takes the signature away: merge, and sign the merge.
- Name the issue in each commit: `#N` for a part of the work, `Closes #N` for the last part.
- Write the changelog entry of a change as a new file in `changes/` ([changes/README.md](changes/README.md)), not in `CHANGELOG.md`.
- Run `./dev land -dry` on the branch first: it runs the checks of the lander on the current branch, and pushes and comments nothing. Then land with `./dev land BRANCH` on a host with a build, or push the branch as `land/NAME`: the lander of the host (`./dev land -watch`) lands it. The lander merges the branch into main, runs the checks of its areas, and pushes to main only when they pass ([docs/dev/dev-tool.md](docs/dev/dev-tool.md)). It comments on each issue with the commit and the milestone, and closes the issues of `Closes #N`. A failed land comments on the issue with the failed checks and keeps the branch.
- Use the shared Zig cache of the repo in each worktree: `~/Projects/.cache/ztcl-zig` (`zig build --cache-dir ~/Projects/.cache/ztcl-zig`). Do not delete it. The lander prunes it at 30 GB.
- CI does not run on a push. The release agent starts a full run of main each hour. It fixes a small failure, and writes a ticket for each other failure.


Build jobs: `zig build` runs as many steps at once as the CPU has cores. With few agents on a host, use the default (no `-j`). Lower `-j` only when memory is short (each LLVM compile of the `ztcl` program uses 3 to 4 GB).
