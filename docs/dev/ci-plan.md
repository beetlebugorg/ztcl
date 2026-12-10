# The plan of a CI run (issue 1718)

The rules of the owner (2026-12-06):

- Build the project once in each CI run, and reuse that build in each job.
- Never run a job for a part that did not change. Never compile a target that the pull request does not touch.
- Keep making CI faster until it is very fast.

## The job graph

```
plan ──┬── build-linux-GROUP (one job each) ───────┬── test, cli, fuzz, sqlite, docs, site, doc-examples
       │                                           ├── cext, cext-wasm, build-native, size-cliffs, suite
       │                                           ├── wasm, wasm-aot, wasm-point, wasi, device-examples, wasm-engine
       │                                           └── suite-full, suite-9 (full run)
       ├── build-macos (one job for each config) ── cext-macos, wasm-point-macos, jit-macos (full run)
       ├── modmap, check-targets, android, ios, jit-arm64-linux, html (each compiles for itself)
       └── test-full, build-native-full (full run on macOS and Windows; each compiles for itself)
linux-ok: each Linux job.  run-time: each job.  report: each job (main only).
```

1. **plan** runs `./dev check plan` (`tools/dev/check/plan.tcl`) with tclsh. It needs no Zig. It maps the changed files to areas (`tools/dev/check/areas.tcl`): a Zig file selects each area whose roots reach it through `@import` and `@embedFile`, and any other file selects the areas of its globs. The areas turn on keys, and the job table of `plan.tcl` maps the keys to the jobs and to the Zig steps that each job needs. The outputs are the keys, the matrix of each build job, the configs of each job (`cfg_JOB`), and `inputs`: the hash of the build inputs.
2. **build-linux-GROUP** and **build-macos** run one job for each group of configs of the plan. A config is one set of options, such as `debug`, `safe` (ReleaseSafe), or `web` (the WebAssembly libraries). The groups of Linux are `native` (debug), `utest` (`dtest`: the unit tests of the debug build), `gc`, `nojit`, `safe`, `fast`, `point` (`prt`: the runtime of point procs, two ReleaseFast programs), `aot`, `cext`, `fuzz` (`fz`: the fuzzers of the full run), `wasm` (web), `cwasm`, `wasi` (wasi and the two lifts), and `rt` (the runtimes). Each group of Linux is a job of its own (`bl_GROUP` of the plan), so the groups compile at the same time, and each later job needs only the build jobs of its groups. A long compile has a group of its own, so that a job that does not use it does not wait for it: Test and the Tcl suite need only `native`, the unit test groups, and `safe`. On macOS, each config is in one group. The job runs one `zig build` for each config of its group, in one Zig cache, with the steps of the plan. A step that runs a test or a tool goes to the step `compile` of `build.zig` (`-Dcompile=test`): it compiles the step and runs no test or tool. The job packs its Zig cache with zstd and uploads it as the artifact `zc-PLATFORM-GROUP`.
3. **Each other job** downloads the groups that it needs (the action `use-build`) into `.zig-cache`, and runs the same commands as before, such as `zig build install test`. Zig finds each compile step in the cache, so the job only runs the tests and the tools. A test on a development machine: after `zig build install compile -Dcompile=test` (223 s), `zig build install test` compiled no step and took 44 s, also after a `touch` of each source file.
4. **Reuse across runs.** A push to main compiles each step of each config that its jobs need, and saves the cache with the key `zc-OS-ZIG-GROUP-INPUTS`. A pull request with the same build inputs restores that cache, and its build jobs compile no step. Another pull request restores the newest cache of main for the config, so Zig compiles only what the pull request changed. Past 12 GB, a build starts with no cache, so the cache does not grow with no end.
5. **Runner time.** The job `run-time` writes the line `runner-time N s in M jobs` to the summary of the run, with a table of the jobs, and uploads the artifact `run-time` (`run-time.tsv`) for the dev panel.

The build inputs are `build.zig`, `build.zig.zon`, each file of `src/`, each file that a Zig root of `build.zig` reaches, and each other path of `b.path` in `build.zig`. A file that the hash misses can make a cache of main look current. The jobs then compile that part again, with the same results: the Zig cache checks each file itself.

### The CPU of a build

A native build of Zig uses the CPU of the machine, and the cache keys have the CPU. The runners of GitHub differ in their CPU, so the action `use-build` sets `ZTCL_CPU` (`x86_64_v3` on Linux x64, `apple_m1` on macOS arm64), and `build.zig` takes it as the default of `-Dcpu` and as the CPU of the host. The host CPU matters: the generators of the ghostty package are programs of the host, and a generator of another CPU writes its output to another path of the cache. Each compile that reads that output then misses the cache. The second live run of #1720 showed this: the jobs after the build compiled again (the runner, the runtimes, and the WebAssembly libraries).

The action `compile-report` ends each job on the build of the run. It prints a warning for each new program, library, or object file in the Zig cache, and the line `zig-cache: N new compile outputs`. With the variable, `zig build` configures again on each run: the cache of the configuration does not see the environment.

### The Zig cache keeps absolute paths

A copy of the tree and its cache in another folder compiled again. The build jobs and the other jobs have the same work directory on the runners of GitHub. The container of our own runner has another work directory, so `ci.yml` no longer uses that runner.

### The cloud runners

Each Linux job that builds or tests runs on an EC2 Spot instance (#1718): the label `ztcl-cloud` for x86_64 and `ztcl-cloud-arm` for arm64. Each instance runs one job and stops. Its work directory is `/home/runner/work` and its HOME is `/home/runner`, as on GitHub, so a cache from a runner of GitHub is a hit on a cloud runner, and the other way. Each label has one CPU family (AMD Zen 4, Graviton3), so the programs that Zig builds for the host also hit the cache. The small jobs that compile nothing (`plan`, `modmap`, `report`, `linux-ok`, `run-time`) run on `ztcl-cloud-small` (2 vCPU). The dispatcher keeps one idle runner of that label, so `plan` starts at once. A pull request from a fork runs on GitHub. The repository variable `CLOUD_CI=off` moves each job back to GitHub. The dispatcher sets it when the spend of a day reaches its cap.

## The changes of the jobs

Each check of the old `ci.yml` is in the new one, with the same command. A script compared each command line of the old file with the new file. The lines that differ:

| Old | New | Reason |
|---|---|---|
| Job `changes`, `./dev check select` | Job `plan`, `./dev check plan` | The plan also gives the builds. A pull request diffs its merge commit against the first parent. The base commit of the event can be older than the base of the merge: #1695 changed only the site, but its diff had the files of main since its base, so each job ran. |
| The output `self` and `container` (our own runner) | none | The paths of the Zig cache (above). |
| Job `quick` | Job `test` | The format, `zig build install test`, and `bench/sum.tcl` ran in `quick` and again in `test` on each pull request. |
| The cache `zig-test-*` and its steps in `test`, `doc-examples`, and `quick` | The action `use-build` and the cache `zc-*` | One cache for each config. |
| The branches `if [ "$RUNNER_OS" = Linux ]` of `test` | `test` (Linux) and `test-full` (macOS, Windows) | Each job runs on one system. |

The jobs that changed their form:

- `test` is four jobs: `test` (the format and the unit tests of the three builds), `cli` (the checks of the runner as a program), `fuzz` (the fuzzers and the TLS sets), and `sqlite` (the fresh package). The checks of the pages against the runner ran in `test` and in `docs`. They run in `docs` only.
- `docs` is two jobs: `docs` (the checks of the pages against the runner) and `site` (the site, its live examples, and the checks in Chrome).
- Each fuzzer and test set runs when a file that its program reaches changes: `tls` (Wycheproof, x509-limbo, the x509 fuzzer, the interop test), `fuzz_virtio`, `fuzz_dns`, and `markdown`. The fuzzer of random procs runs with the unit tests.
- `modmap` runs when the code changes. It ran on each run.
- `cext`, `cext-macos`, `cext-wasm`, and `wasm-engine` (the area `cext`) run when a file of the C packages, libztcl, or the wasm engine changes. The area has no roots, because each root reached all of `src/`.
- A fuzzer runs only in the full run of each night, so the build of a fuzzer program has the key `full` in its job, and a pull request does not compile it.
- `check-targets`, `android`, and `ios` (the key `code`, area `targets`) run when a Zig file of `src/` that depends on the target changes: its text has a switch on the OS or the CPU, the system calls, C, or threads (`-match` in `tools/dev/check/areas.tcl`). `packaging/`, `build.zig`, and `build.zig.zon` turn them on too. Each other change leaves them to the full run of each night.
- `jit-arm64-linux` (the key `native`) and the AOT steps of `cli` (the key `jit`) run when a file of the JIT or the VM changes: `src/jit/`, `src/jit.zig`, `src/vm.zig`, `tests/jit/`, and the JIT and AOT tools. The area `jit` has no roots, which reached all of `src/`. Each other change leaves them to the full run of each night.
- A change of the website (`docs/site/`, `tools/docs/site.tcl`, `tools/site-*`) runs only `site`. It ran the examples of the pages too.

The jobs that compile for themselves, and the reason:

| Job | Reason |
|---|---|
| `check-targets` | The check is a compile of each target. It keeps its own cache of main. |
| `android`, `ios` | A build for another target is the check. |
| `jit-arm64-linux` | The only job of arm64 Linux. It keeps its own cache of main. |
| `sqlite` (its check) | The check fetches and compiles the package with a new cache. |
| `build-native` (`tests/strip.tcl`) | A stripped program is a build of the runtime with the features of one script. |
| `modmap` | It compiles only the small tool `tools/build/modmap.zig`. |
| `html` | The HTML parser of `src/html/` is a Zig module of its own that imports only std. `zig build html-test` compiles it and the runner of `tests/html5lib/` in a few seconds, so a change of the parser runs this job alone. |
| `wasm-engine` (`tests/wasm/run.tcl`) | It compiles one small WASI program with `zig build-exe`. |
| `test-full`, `build-native-full`, `jit-macos` | They run only in a full run, and `test-full` and `build-native-full` are the only jobs of their system. |

## The plan on the last 30 merged pull requests

`./dev check plan` gave the jobs of each pull request from its files, and `./dev check prove` compared them with its run of CI. Columns:

- Jobs before: the jobs of the old run, with `changes` and `Linux ok`.
- Left-out jobs: the runner time of the old jobs that the plan does not run.
- Compile steps in kept jobs: the runner time of the steps that only compile (`Run zig build ...`, `Build the runtimes`, `Build the stub library and ztcl-host.wasm`) in the old jobs that the plan keeps. The build jobs do this work once. Steps that compile and test in one command, such as `Build and test`, are not in the column, so the column is a low bound.

The plan reads the import graph of the branch. The graph at the commit of each pull request can differ a little. GitHub gives at most 100 files for a pull request (#1690). The runs of #1643 to #1655 are from the time when a pull request ran only the quick jobs, and main ran the others after the merge.

| #1710 | 27 | 25 | 25 | 8409 s | 0 s | 2052 s |
| #1709 | 1 | 6 | 1: site | 1152 s | 498 s | 230 s |
| #1706 | 9 | 25 | 25 | 8939 s | 0 s | 2166 s |
| #1696 | 12 | 25 | 24 | 9417 s | 0 s | 2323 s |
| #1695 | 20 | 25 | 1: site | 8646 s | 8014 s | 148 s |
| #1690 | 100+ | 25 | 25 | 9308 s | 0 s | 2356 s |
| #1689 | 11 | 25 | 25 | 9687 s | 0 s | 2374 s |
| #1677 | 23 | 25 | 25 | 8998 s | 0 s | 2712 s |
| #1675 | 9 | 25 | 25 | 9178 s | 0 s | 2244 s |
| #1674 | 7 | 6 | 3: doc-examples, docs, site | 907 s | 24 s | 244 s |
| #1672 | 25 | 25 | 25 | 8339 s | 0 s | 1952 s |
| #1669 | 10 | 6 | 3: doc-examples, docs, site | 1003 s | 24 s | 338 s |
| #1666 | 14 | 25 | 24 | 9439 s | 0 s | 2413 s |
| #1665 | 34 | 25 | 25 | 8126 s | 0 s | 1599 s |
| #1664 | 5 | 25 | 25 | 8864 s | 0 s | 2162 s |
| #1662 | 13 | 25 | 25 | 9284 s | 0 s | 2332 s |
| #1661 | 5 | 25 | 24 | 9737 s | 0 s | 2470 s |
| #1660 | 6 | 25 | 24 | 8717 s | 0 s | 2457 s |
| #1659 | 13 | 25 | 24 | 9164 s | 0 s | 2280 s |
| #1658 | 6 | 25 | 24 | 8737 s | 0 s | 1975 s |
| #1655 | 6 | 5 | 24 | 878 s | 0 s | 200 s |
| #1653 | 2 | 5 | 24 | 830 s | 0 s | 191 s |
| #1652 | 43 | 25 | 25 | 9181 s | 0 s | 2161 s |
| #1651 | 4 | 5 | 24 | 782 s | 0 s | 168 s |
| #1650 | 13 | 5 | 25 | 942 s | 0 s | 210 s |
| #1649 | 4 | 5 | 24 | 822 s | 0 s | 203 s |
| #1647 | 27 | 5 | 25 | 879 s | 0 s | 153 s |
| #1646 | 8 | 5 | 24 | 1032 s | 0 s | 282 s |
| #1644 | 3 | 4 | 3: doc-examples, docs, site | 691 s | 18 s | 213 s |
| #1643 | 4 | 5 | 24 | 974 s | 0 s | 223 s |

Total: 173062 s before. The plan leaves out jobs of 8578 s (4%). The kept jobs have 40831 s of compile steps (23%).

Total: 173,062 s before. The plan leaves out jobs of 8,578 s (4%). The kept jobs have 40,831 s of compile steps (23%).

The website change #1695 had 8,646 s. The plan runs only `site` and the build jobs of the configs `debug` and `web`. The old job `docs`, with the same checks, took 632 s, of which 148 s were a compile. A change of `src/` selects nearly each job, because each job tests the runner and the runner reaches nearly each file of `src/`. For such a change the saving is the compile: the runner, the test binaries, and the WebAssembly libraries compile once in the build jobs, in place of once in each job. Issue 1685 (tests by measured coverage) is the next step for these changes.

## What a live run must show

- The time of each build job: cold, from the cache of main, and with an exact hit of the cache.
- That a job after the build job compiles no step: its `zig build` lines show no compile step. A miss of the cache still gives correct results, with a compile.
- The size of each artifact `zc-*` and the time of its download.
- The runner time of a pull request of the website, of `docs/modules/`, and of `src/`, against the goals of issue 1718: under 5 min for the website, under 20 min for a usual change of `src/`.
- That `apple_m1` is a CPU of the macOS runners.
