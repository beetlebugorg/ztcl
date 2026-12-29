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
| The jobs and builds of a CI run | `./dev check plan -base origin/main` |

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

## The contract of a check

A check is a Tcl body in the file of its area (`tools/dev/checks/AREA.tcl`).
The tool runs each body in a child process (`./dev check exec NAME`), with
a time limit, and the output of the child goes to the log of the check. The
body tells the run what it found with the procs of `tools/dev/check/api.tcl`:

| Proc | Event | Description |
|---|---|---|
| `step TEXT` | step | A part of the check starts. The panel shows it as the state of the row. |
| `metric NAME VALUE ?UNIT? ?-better low\|high?` | metric | A number: a count, a size, a time. The panel shows it with its trend. |
| `case NAME ok\|fail\|skip ?DETAIL?` | case | One test case of the check. The panel shows the cases and their counts. |
| `shot PATH ?TITLE?` | shot | A picture (PNG) that the check made. The panel shows it. |
| `artifact PATH ?TITLE?` | artifact | Any other file that the check made, such as a report. |
| `fail REASON` | | Ends the check as a failure with this reason. |

Each proc writes one line `##dev KIND ...` to the output. The parent reads
these lines as they come and records them as events (`events.tsv`). So a
program in another language (sh, Node, Zig) gives the same records when it
prints the same lines.

The run adds these to each check, with no work in the body:

- **time**: the seconds of the check.
- **peak memory**: the largest sum of the resident memory of the processes
  of the check, read from `/proc` each half second (Linux only).
- **signature**: on a failure, a short hash of the reason and the names of
  the failed cases, with the numbers, paths, and times taken out. The same
  signature in two runs is the same failure. The panel marks a new failure,
  a failure that repeats, and a check that passes and fails with no change
  (a flaky check).
- **hash of each shot**: the panel marks a picture that changed since the
  last run.

A **measure** (`measure NAME AREA BODY`) is a check that records metrics for
the graphs, such as the size of each wasm library. It never fails: an
error of its body is a note of the run.

The comment above a check in its file is its description: `./dev check
list`, the panel, and the report show it.

The other procs of the API:

| Proc | Description |
|---|---|
| `sh COMMAND` | Runs a shell command. A failure fails the check. |
| `zig ARGS...` | Runs `zig` with the memory cap. |
| `runner ?MODE?` | Builds the `ztcl` program in MODE (`debug`, `safe`, or `fast`) into `.dev/out/MODE`, one time in each run, and gives its path. So the order of the checks does not matter. |
| `ztcl ARGS...` | Runs the Debug `ztcl` program as a tclsh, with `file`, `channels`, and `exec`. |
| `expect A OP B MESSAGE` | Fails the check when `A OP B` is false. |
| `same PATH TEXT` | Fails the check when the file does not have this text, and keeps the new text as an artifact. |
| `tmp NAME` | A new folder of the check inside the folder of the run. |

## The report

`./dev report` draws the pictures of a run in ztk `--headless`, with the code
of the panel, and writes a summary in Markdown:

| File | Description |
|---|---|
| `panel.png` | The panel with the results of the run. |
| `checks/NAME.png` | A card for each check: the state, the time, the peak memory, the bar of the cases, the reason and the signature of a failure, and a graph of each metric over the last 30 runs. |
| `shots/NAME/` | The pictures that the checks took. |
| `run/` | The events and the logs of the run. |
| `summary.md` | The totals, the failures with their signatures, a table of the checks with a sparkline of each metric, and the cards of each area. |

In CI, the summary goes to the summary of the job, with `-base` set to the
URL where the pictures are.

The detail pane of the panel shows the same records in four tabs: Log,
Cases, Metrics (the graphs), and Shots.

## The land

`./dev land REF` is the only way to main (AGENTS.md). There are no pull
requests. The guard of Claude Code denies `gh pr create`, `gh pr merge`,
and a push to main. REF is a local branch, a commit, or a pushed branch
`land/NAME`. Run `./dev land -dry` on the branch before a push: it runs the
checks of the lander on the current branch, and pushes and comments
nothing. A check of format or of a generated file (fmt, copyright,
cli-doc, shell-table, module-tables, wit-doc) that fails gets a commit
of its fix, and runs again. The command:

1. Takes the lock of the repo, the file `GITDIR/dev-land/lock`. A second
   land on the same machine waits. A lock of a process that is gone is
   stale.
2. Fetches main, and merges the branch into origin/main in the temp
   worktree `ztcl-land` of `$DEV_WORKTREES`, else of `/data/fx` when the
   host has it, else beside the main checkout. A conflict stops it.
   No commit changes, so each keeps the signature of its author.
3. Builds the `ztcl` program and runs
   `./dev check run -changed origin/main -land`. `-land` adds `unit`
   always and `wasm-build` for a change of `src/`. A change of `src/` or
   `build.zig` also runs `check-targets` (each target, with no output
   file) and `strip-compile` (the build with each feature left out). It
   leaves the slow
   checks of the list `later` of `tools/dev/check.tcl` to the nightly run
   of main. `-slow` runs them too. With `-land` the checks run in three
   lanes (see "The lanes" below).
4. Runs each failed check on main too, at the same commit. When each
   failed check fails on main too, the land goes on, and the comment
   names those checks. `GITDIR/dev-land/main-SHA.tsv` keeps the states
   of main, so a check runs at most once for each commit of main.
5. Fetches main again. When main moved during the checks, it merges and
   runs the checks again, at most 3 times (`-tries`). Then it looks at the
   signature of each commit, lets GitHub make and sign the merge, and
   moves main to it.
6. Comments on each issue that the commits name (`#N`): "Landed in SHA,
   ships in MILESTONE", with the checks and their times. It closes the
   issues of `Closes #N`, and deletes the branch `land/NAME`.

A failed land comments on each issue with the failed checks and keeps
the branch. `./dev land -watch` runs on one host of each repo. Each
minute it fetches the branches `land/*` of origin and lands them, oldest
first, so a cloud session or another host lands with a push of
`land/NAME`. It does not land a failed commit again until a new push.

The `.zig-cache` of each worktree of the lander is a link to the shared
cache of the repo, `~/Projects/.cache/ztcl-zig` (`$ZTCL_ZIG_CACHE`). Each
worktree of an agent uses it too, with `--cache-dir`. Agents never delete
it. The lander prunes the oldest outputs when it has more than 30 GB.
`-wrap CMD` runs the build and the checks under CMD, such as a slot for
builds. `-dry` checks and pushes nothing.

### The lanes

`./dev check run -jobs N` runs N checks at the same time; `-land` runs
three. Each lane is a tree of its own at the commit of the run: the tree
of the run, and the worktrees `TREE-lane2` and on beside it. So no two
checks at the same time share `zig-out` or `.dev/out`, where about 20
checks install with options of their own. The lanes share the Zig cache
of the tree, and the run removes them at its end, also after a
failure. `dev::land::dropTree` removes the lanes of a run that was
stopped. A lane has a mark, the file `dev-lane` in the git folder of its
worktree, and only a folder with that mark goes: a folder of a person
named `TREE-lane2` stays, and the run stops with its name.

- A check and the checks that read its output (`-uses`) run in one lane,
  in the order of the table.
- The quick checks run first, so a broken one fails the run in its first
  minutes. Then the longest units run first. The times come from the
  runs before, in `GITDIR/dev-check-times.tsv`.
- The checks of the list `alone` of `tools/dev/check/lanes.tcl` measure
  time on the machine. They run at the end, one after another.
- At most `-builds` runs of zig at the same time (2): a program `zig` at
  the front of the `PATH` of each check waits for a free slot. The time
  that a check waits does not count against its limit, while the `zig`
  that waits lives. A slot is free again when its process is gone, or
  when it has no pid for 10 s (`DEV_ZIG_BARE`). A wait of more than 30
  minutes (`DEV_ZIG_WAIT_MAX`, in seconds) fails the check.
- Each check of the plan gets a result: a check with none fails.
- A tree with changes that are not committed runs in one lane, and so
  does a run on Windows.

The workflow `main-check.yml` runs after each push to main: one build,
`zig fmt --check`, and the checks of the reference and of the pages. When
it fails, it comments on the issues of the commit.

## The fast lander

`./dev lander` lands the `land/*` branches with no compile (ztcl#2408). A branch lands when it passes the basic checks. The full run of CI each night compiles and tests main. While main is red, only `land/fix-*` branches land.

```sh
./dev lander once ztcl -dry                    # what a pass would do
./dev lander once ztcl                         # one pass
./dev lander check ztcl origin/main HEAD       # the basic checks of a range
./dev lander check ztcl origin/main HEAD -dir .  # the same checks on this worktree
./dev lander hook                              # run those checks before each push of land/NAME
./dev lander watch                             # a pass every 60 s
./dev sep                                      # the separation of the branches in flight
./dev sep order                                # an order to land them
```

`./dev lander hook` writes the hook pre-push of git of the checkout (all its worktrees share it). Before a push of a branch `land/NAME`, the hook runs the basic checks from the merge base with main, in less than a second. A branch that the lander would skip for a missing test, a missing changes entry, or zig fmt then fails at the push. `git push --no-verify` skips the hook.

A pass does these steps:

1. It fetches, and makes the worktree `WORK/lander-REPO` at origin/main.
2. It takes each `land/*` branch in the order of its last commit.
3. It deletes a branch with no commit beyond main, and logs GONE.
4. It merges the branch into the stack, so each commit keeps the signature of its author. A conflict skips the branch: its author merges main into it, and signs that merge. A commit with no valid signature of an agent skips the branch too. GitHub makes and signs the merge that goes to main (`tools/dev/sign.tcl`).
5. It runs the basic checks of `tools/dev/lander/checks.tcl`, and the Docs proof for a change of the Docs build. A failed proof runs again when main has moved, since a change on main can fix it.
   A branch that changes the guard of the lander and of CI never lands: `.github/`, `tools/land.tcl`, `dev`, `dev.cmd`, `tools/dev.tcl`, `tools/dev/`, `zig-out/`, `.dev/`, or `handoff/`. Such a change lands only by hand, after a read for security. The list is the same as in the door of the hub, and the job with rights on GitHub looks again for itself, whatever its file of verdicts says.
6. It pushes the stack to main. Then it logs LANDED, comments on each issue that a commit names, and deletes the branches. A commit can name a picture of the repository with a line `Shot: PATH`. The comment on each issue that the commit names then shows the picture, at the landed commit. Add a picture to a repository only for its own use, never only for an issue. `./dev lander shots REPO BASE TIP N` prints the pictures of a comment.

A skip goes to the events log once for each branch and tip. When the branch needs a change, such as a missing test or a conflict, each issue that its commits name gets one comment with the reason. A branch that waits for a freeze to end or for a Docs run gets no comment.

Each pass writes `WORK/waiting-REPO.txt`, one line `NAME: REASON` for each branch that only its author can cure: no test, no docs, a conflict, a branch behind main. `./dev lander once` prints each line, and on GitHub the publish job goes red on them, with one line for each in the summary. A green run of Land has no such branch. A tip in `tools/land-hold.txt` is not on the list.

### The lander on GitHub

The workflow Land (`.github/workflows/land.yml`) runs a pass each 5 minutes on GitHub, in two jobs. The checks run tools of the branch, such as `tools/check-repo.tcl`, so the job that runs them has no rights:

- `./dev lander once ztcl -check FILE` merges and checks each branch, and writes one line `NAME TIP ok`, `NAME TIP skip WHY`, or `NAME TIP gone` to FILE. It pushes nothing and comments on nothing.
- `./dev lander once ztcl -publish FILE` has the rights. It fetches the tips itself and lands a tip only when FILE says `ok` for it. It runs no code of a branch: it makes the stack, the Docs proof, the push, and the comments with the tools of main. A tip with no line waits for the next pass.

A tip in `tools/land-hold.txt` on main never lands, on GitHub or on a host: the first word of each line is the full hash of the tip. A new commit on the branch lands as usual.

The basic checks are a table. Each row has a name, the repositories of the row, and a body that gives the reason of a skip:

| Check | A branch fails when it |
|---|---|
| `symlink` | adds a symbolic link |
| `cache` | adds `.zig-cache`, `zig-cache`, or `zig-out` |
| `localpath` | adds a path `/home/NAME` or `/Users/NAME` (ztk) |
| `reference` | adds a command with no entry in `docs/reference/` (ztcl); a line `No-ref: REASON` skips it |
| `sitemenu` | adds a page of `docs/modules/` or `docs/commands/` that is not in `docs/site/fm/pages.fm` |
| `zigfmt` | changes `src/` with Zig files that fail `zig fmt --check` |
| `test` | changes `src/` with no test file, no new test block, and no new line of code in a test block; a line `No-test: REASON` skips it |
| `docs` | changes `src/` with no change of `docs/`, `changes/`, or `book/` |
| `filesize` | makes a file of `src/` longer than 2,000 lines, or than its row in `tools/build/file-size.tsv` on `main`, or raises a row; a file past its limit can get shorter |

A change of white space only, a branch of `zig fmt` commits only, and a change of tests only need no test and no docs.

The settings of the host are not in git. The file `$DEV_LANDER`, else `~/.config/ztcl-dev/lander.tcl`, holds a dict with these keys:

- `work`: the folder of the worktrees, the locks, and the freeze files.
- `events`: the events log.
- `next`: the name of the next release. A name that is already a tag of the repository goes up to the first number with no tag (`v1.0.0-beta.20` gives `v1.0.0-beta.21` after its tag), so a comment never names a release that does not have the change. `./dev lander next REPO` prints the name.
- `repos`: each repository name and its checkout.
- `ignore`: the branches that never land.
- `identity`: `NAME <EMAIL>`, the author and the committer of each commit that lands. With no key, the lander does not check them.
- `agents`: the start of the names of the GitHub Apps of the agents, such as `beetlebug-`. Such an agent can be the author too, and then the commit needs a line `Co-authored-by` with the owner.

The file `tools/dev/lander/settings.tcl` names the default of each key. `tests/dev/lander.tcl` (the check `lander`) runs the passes on a test repository with a bare origin.

## The store of finished builds

Main check builds each commit of main once, and keeps the programs of `zig-out/bin` for 30 days as an artifact of its run. The name of the artifact has the platform and the hash of the build inputs (`./dev check plan`), such as `ztcl-build-linux-x86_64-2cb4f29c1dfe7e7b`. A commit that changes no build input, such as a change of a page or of a Tcl tool, has the build of its parent. The build has the CPU level `x86_64_v3`, so it runs on each such machine.

```sh
./dev store key        # the name of the build of HEAD on this host
./dev store fetch      # put that build into zig-out/bin, with gh
```

A new worktree of main fetches its build in place of a compile. `fetch` fails when the store has no build with that name, such as for a change of `src/`, or on a platform that Main check does not build: then build with `zig build`. Main check builds Linux x86-64 and Windows x86-64.

## The gate of main

`./dev gate` compiles and tests main, since the fast lander lands with no compile (ztcl#2408).

```sh
./dev gate once ztcl     # one run on origin/main
./dev gate watch         # each hour; while a main is red, only the red repositories, each 10 min and within 1 min of a new commit on main
```

A run does these steps:

1. It makes the worktree `WORK/gate-REPO` at origin/main.
2. It runs the steps of the repository with the cache `WORK/cache-REPO`. For a missing file of the cache, it runs them once more with a fresh cache.
3. It reads the runs of GitHub on the same commit. A failed run of `Main check` or `Docs` makes the gate red. The key `workflows` of the settings names other workflows for a repository. A workflow that a person starts by hand to test something does not count.
4. Red: it writes the failures to `WORK/freeze-REPO` and logs RED. While the freeze file exists, the lander lands only a `land/fix-*` branch with a commit line `Fixes main: TEXT`, where TEXT is a part of the freeze file, such as the name of the failed check or test. Any other branch waits, whatever its name.
5. Green: it removes the freeze file and logs GREEN.

The gate runs each hour, so the lander does not wait for it. Before each pass, the lander reads the last finished run on main of each workflow of the gate (Main check and Docs) on GitHub. A cancelled run does not count. When one failed, the lander writes the freeze file with the mark `(lander,` and logs RED. A freeze with this mark goes when the runs pass again. A freeze of the gate goes only when the gate is green.

The steps of ztcl are `zig fmt --check`, `zig build`, `zig build test`, a build for Windows and for macOS from Linux (`-Dtarget`, each in its own prefix under `zig-out/`), `zig build wasm`, and a build for `wasm32-wasi`. The steps of ztk add the wasm build, libztk, and the Go and Rust bindings before the two builds for Windows and macOS. The key `steps` of the settings of the lander gives the steps of a repository in place of the table. The key `wrap` gives a command prefix for the steps, such as a slot of the host that limits the builds at once. `tests/dev/gate.tcl` (the check `gate`) runs the gate on a test repository.

## The queues of the workers

`./dev queue` keeps the queue of each worker as data (ztcl#2408). Each worker always has a now item and a next item, so that no worker waits on a gate.

```sh
./dev queue                          # one line for each worker
./dev queue worker cloud-worker1 -session ID
./dev queue add cloud-worker1 ztk#2245 ztk#2251
./dev queue first cloud-worker1 ztk#2374   # the new now item; an item of the queue moves
./dev queue note cloud-worker1 land/2374-hide pushed
./dev queue done cloud-worker1       # the next item becomes the now item
./dev queue short                    # the workers with fewer than 2 items
./dev queue sync                     # a now item with a closed issue is done
```

```text
cloud-worker1    now ztk#2374       next ztk#2245       +1  | land/2374-hide pushed
```

An item is an issue, such as `ztk#2374`, with optional words after it. The file `WORK/queue.tcl` of the settings of the lander holds the queues, and each change writes a line QUEUE to the events log. `tests/dev/queue.tcl` (the check `queue`) runs each subcommand, and `sync` with a fake `gh`.

## The ledger

`./dev ledger` measures the work (ztcl#2520): the lander writes one row of numbers for each land to `WORK/ledger.tsv`, so that a change of the process or of a tool shows in the time and the cost. The file stays in the work folder of the lander, not in git, and a row has no host and no user name.

```sh
./dev ledger                   # a summary for each day
./dev ledger -week             # a summary for each week
./dev ledger -json             # the rows, with the rework of each one
./dev ledger mark land/fix-x   # before the push: the numbers of the worker
./dev ledger tools             # the commands of ztcl code by cost, 7 days
./dev ledger reviews           # the reviewers by the true rate, 30 days
```

A row has the time of the land, the repository, the commit of main, the branch, the issues, the model, the wall time in seconds from `./dev start N`, the tool calls, the tokens, and the count of failed checks of the lander before the green land. The rework is the count of the later commits of main with a line `Fixes main:` that names the commit; `./dev ledger` counts it when it prints.

The numbers of the worker cross from its host to the host of the lander as the ref `refs/ledger/land/NAME`: `./dev start N` writes the start time to `.git/dev-start/N`, and `./dev ledger mark` pushes a commit with an empty tree and one line, `START MODEL CALLS TOKENS`, each a number or `-`. With `-log FILE` it takes the calls, the tokens, and the model from a session log of Claude Code. The lander reads the line as 4 fields and rejects any other text, writes the row after the push to main, and deletes the ref of the branch that it landed. A missing or a bad ref gives empty fields: it never stops or delays a land.

`ztcl code` writes one line for each command to `ztcl-code/cost.tsv` in the shared git folder (ztcl#2521): the time, the command, the bytes of its output, and its run time in microseconds. The line has no text of the command or of its output. `./dev ledger tools` lists the commands by bytes of output, with the runs, the bytes for each run, and the milliseconds for each run. `-days N` sets the period.

A land that a review agent checked carries two lines in a commit (ztcl#2522): `Reviewer: NAME MODEL`, then `Review: F1 fixed, F2 false, F3 skipped`, with one mark for each finding of the review. `fixed` is a true finding that the branch fixes, `false` is a wrong finding, and `skipped` is a true finding left for later. The lander writes one row for each review to `WORK/reviews.tsv`, and `./dev ledger reviews` lists each reviewer and model with its true rate: fixed / (fixed + false). `./dev land` warns when a branch has a `Reviewer:` line with no `Review:` line. A land with no review needs neither line.


## The retro

`./dev retro` gives one proposal from the numbers of the work since the last retro (ztcl#2523). It reads the events of the lander, the ledger rows and the review marks of the last day, and the cost file of `ztcl code`. The proposal comes from the first rule that the numbers meet:

1. A red gate after a green land: a check of the land for the most common cause.
2. A reason of a skip that 3 or more lands hit: a step for the worker before the push.
3. A reviewer with 5 or more marked findings and a true rate under 50%: a smaller part for it in the reviews.
4. A median of 2 or more failed checks before a green land: `./dev land -dry` before each push.

It also names the command of `ztcl code` with the most output. The text goes to stdout and to `WORK/retro/DAY.md`, and `WORK/retro-mark` keeps the place in the events log, so the next run reads only new events. `-all` reads the whole log and keeps the mark. A proposal changes nothing: the owner approves it, and then it lands as code. Run it once a day, at the end of the work day, on the host of the lander. With `-issue` it also files the command of `ztcl code` with the most output as an issue of the Idea form, with the numbers and no milestone (ztcl#2525). It files no second issue while one with the same title is open. `./dev queue` gives the issue to a worker as any other.

## The rules of the coordinator

`./dev coord` has the rules of the coordinator as code (ztcl#2408, jcode#41). A coordinator, such as an agent of jcode, runs `./dev coord tick` in a loop and carries out its actions. Only the action `wake` needs a decision of a model.

```sh
./dev coord tick     # the actions for the new lines of the events log
./dev coord tools    # the tools of a coordinator agent
```

`tick` gives one action on each line, as a Tcl list:

- `send WORKER TEXT`: tell a worker about its work, such as a skip of its branch, or its next item after a land.
- `wake TEXT`: a decision for the coordinator, such as a red main, a skip of a branch that no worker owns, or a worker with fewer than two items.

| Event | The action |
|---|---|
| SKIP for a Docs run | none |
| SKIP for another reason | `send` to the worker whose queue has the issue of the branch (`land/N-NAME`), else `wake` |
| LANDED | `./dev queue sync`, then `send` the next item to the worker of each issue |
| RED, ERROR | `wake` |
| GREEN, GATE, GONE, QUEUE | none |

`tick` keeps its place in the events log in `WORK/coord-offset`, and reads only whole lines. A worker with fewer than two items gives one `wake` until it has two items again. The workers of the key `platform` of the settings get no such `wake`: they take only work that needs their platform.

`tools` gives a dict: the name of each tool, its description, its arguments with a pattern for each value, and the argv that it runs with no shell. `tests/dev/coord.tcl` (the check `coord`) runs `tick` on an events log with each kind of line.

## The layout

```
dev, dev.cmd         The entries. They run tools/dev.tcl.
tools/
  dev.tcl            The frame: loads the files, parses the options, prints the help.
  dev/
    lib/             The shared procs: base.tcl (files, git, run), paths.tcl
                     (the graph of imports and the globs).
    check.tcl        ./dev check: run, list, why.
    land.tcl         ./dev land REF: the only way to main.
    land/parts.tcl   Its cache, its run of the failed checks on main, and its issues.
    start.tcl        ./dev start N: the work of an issue on origin, the name of a new branch, and its worktree.
    check/areas.tcl  The areas and their paths.
    check/plan.tcl   ./dev check plan and prove: the jobs and builds of CI.
    check/api.tcl    The procs of a check body (the contract above).
    check/run.tcl    The run of one check: needs, time limit, records.
    check/lanes.tcl  The run of the checks in lanes (-jobs, -land).
    checks/AREA.tcl  The checks of each area, as Tcl bodies.
    suite.tcl        ./dev suite run and compare: the Tcl test suite, and the tests
                     that differ with the JIT.
    suite/           ./dev suite pages and table: the pages of the suite results
                     (suite.md, compatibility.md, compat.json, the chart).
    gui.tcl          ./dev gui: the panel in a window.
    report.tcl       ./dev report: the pictures and the summary of a run.
    panel/           The panel (ztk): main.tcl, model.tcl, side.tcl (the
                     detail pane), chart.tcl, report.tcl, and app.css.
    shot.tcl         The pictures of the browser tests (DEV_SHOTS).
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

## The fast loop

`./dev loop` keeps one `zig build --watch` alive for a worktree, with the
incremental compile of Zig on its own x86-64 backend. Only Linux has it.

| What | Time |
|---|---|
| An edit of `src/value.zig` and `src/agent.tcl`, until `./dev loop wait` ends (the mean of 40) | 2.0 s |
| An edit with an error of the compile | 0.8 s |
| A switch by 20 commits | 36 s |
| The first build of a worktree | 31 to 67 s |
| All unit tests of `src/ztcl.zig`, in 4 processes | 130 s |

Measured with `./dev loop wait` and `./dev loop test`, 2026-12-23, Linux
x86-64, 4 cores, with another build running. It takes 1.6 GB of memory and
1.1 GB of disk, and stops after 30 minutes with no edit and no command. The
program is a Debug build. When a result looks wrong, `./dev loop clean`
removes the state that Zig keeps.

The program of the loop runs the JIT, but it keeps the code outside the
program file (`jit_space` is off). A script with a hot loop takes about 2 s
longer there, one time, unless you give `--no-jit-tier2`. Do not measure speed
with it. A green loop is no check of the JIT: run `tools/jit/jit-diff.tcl` and
`./dev suite run -jit` after a change to `src/vm.zig` or `src/jit/`.

The build starts again, which takes as long as a first build, when
`build.zig` changes, when a file of `src/` is gone, and when an edit changes a
generated file such as `point_rt.wasm` (`src/point_rt.zig` and what it
imports). One case stays: when the import of a file goes and the file does
not, the tests of that file still run.
