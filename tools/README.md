# Tools

The tools of the ztcl repository: checks, benchmarks, generators, and test drivers. Most tools are Tcl scripts. Some are Zig programs that `build.zig` compiles.

## The folders

| Folder | What it has |
|---|---|
| [bench/](bench/README.md) | Benchmarks, size reports, and the nightly records. |
| [build/](build/README.md) | Zig programs of `build.zig`: the test runners, the suite runner, the module map, and the sample disk. |
| [docs/](docs/README.md) | The command reference, the docs site, the changelog, and the checks of the pages. |
| [fetch/](fetch/README.md) | Downloads of outside test data and source, with a pinned version and hash. |
| [fuzz/](fuzz/README.md) | The fuzzers: the JIT, JSON, Markdown, point procs, random procs, and procs compiled to wasm. |
| [gen/](gen/README.md) | Generators of tables in `src/` from standards and outside data. |
| [jit/](jit/README.md) | The checks of the JIT, of the AOT target, and of compiled point procs. |
| [spec/](spec/README.md) | The spec of the bytecode: its checker, the validator made from it, the reference stepper, and the compares with the verifier of the JIT, the interpreter, and the JIT. |
| [suite/](suite/README.md) | The Tcl test suites, tcllib, the thread tests, and the comparisons with tclsh. |
| [test/](test/README.md) | Test drivers: the shell on a pseudo-terminal, TLS, Markdown, JSON, SQLite, and a local model. |
| [wasm/](wasm/README.md) | The WASI build, the post-link pass, and the generators of WIT and Web IDL bindings. |
| [tsan/](tsan/README.md) | The ThreadSanitizer build and its test scripts. |
| [cext/](cext/README.md) | The checks of C packages (`load`) and of the stubs tables. |
| [libztcl/](libztcl/README.md) | The checks and benchmarks of libztcl, the C library. |
| [vm-guest/](vm-guest/README.md) | The guest of `ztcl::vm`: the kernel, the agent, the image, and the KVM tests. |
| [boot/](boot/README.md) | `ztinit`, the first process of a boot image. |
| [macho-sign/](macho-sign/README.md) | The ad hoc signer of the macOS `ztcl` program. |
| [vm-image-verify/](vm-image-verify/README.md) | The check of a signed guest image release. |
| [dev/](dev/README.md) | The dev tool: `./dev check`, `./dev suite`, `./dev ci`, and the panel. |
| [lib/](lib/README.md) | Shared Tcl helpers that the tools load with `source`. |

## The files at the top

| File | What it does |
|---|---|
| `dev.tcl` | The dev tool. Run it through `./dev` (or `dev.cmd` on Windows). |
| `refdoc.tcl` | The entries of the command reference. ztk has the same copy. |
| `doc-style.tcl` | The check of the form of command text on the pages. ztk has the same copy. |
| `pe-imports.tcl` | The check of the DLLs that a Windows program loads at its start. ztk has the same copy. |
| `bloat.tcl` | The check of the dependencies, the sizes, and the start of the programs against `ci/bloat.txt`. ztk has the same copy. |
| `site-a11y.tcl` | The accessibility check of the built site in a headless Chromium. ztk has the same copy. |

The files that ztk also has stay at the top of `tools/`. ztk checks each copy against the file of ztcl at the same path (`tools/check-shared.sh` of ztk). Change them in both repositories.

## How to run a tool

Build the `ztcl` program first:

```sh
zig build
```

Run a Tcl tool from the root of the repository with the `ztcl` program and the capabilities that it needs:

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/ref-coverage.tcl zig-out/bin/ztcl
```

The `ztcl` program gives a script no host access by default. `--allow` turns on each capability that the tool uses:

| Capability | The tool uses it to |
|---|---|
| `file`, `channels` | Read and write files. |
| `exec` | Start programs: the `ztcl` program, `zig`, `git`, a browser. |
| `env` | Read environment variables, and make temp folders. |
| `clock` | Measure time. |
| `socket`, `event` | Serve pages or talk to a browser or a server. |
| `package` | Load modules such as `ztcl::cdp`. |

The top of each tool gives its usage line with its capabilities. Many tools also run in tclsh 8.6. A `ztcl` program with the name `tclsh` turns on the capabilities of tclsh:

```sh
ln -sf ztcl zig-out/bin/tclsh
zig-out/bin/tclsh tools/suite/suite-count.tcl tests/unit/binary.tcl
```

A Zig tool runs through its step of `build.zig`, for example `zig build json-fuzz -- --count 2000`. `zig build --help` lists the steps.

## The dev tool

`./dev` runs the checks of the repository. Each check calls the tools of these folders with the right flags:

```sh
./dev help                 # each command
./dev check list           # each check with its area
./dev check run ref-coverage doc-style
./dev check why tools/jit/jit-diff.tcl
```

[docs/dev/dev-tool.md](../docs/dev/dev-tool.md) describes the dev tool. `tools/dev/check/areas.tcl` gives the paths of each area. A new tool goes into the folder of its purpose, with an entry in the README of that folder.
