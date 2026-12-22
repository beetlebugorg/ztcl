# Tests

This folder has the tests that run a script, a C program, or a web page against a built ztcl. The tests of Zig code are beside the code: in `test` blocks, or in a file `NAME_tests.zig` in `src/`.

Most tests work by comparison. The same script runs in two ways, such as with and without the JIT, or in ztcl and in the original tclsh, and the two outputs must be equal.

## Where to start

```sh
zig build test                      # the Zig tests and tests/unit/
./dev check run -changed origin/main    # the checks for what your branch changes
```

A new test of a Tcl command goes in [unit/](unit/README.md). It is one line, and it needs no build. On Linux, run the commands under the memory cap of [AGENTS.md](../AGENTS.md).

## The folders

`ztcl` in the table stands for `zig-out/bin/ztcl`. The first lines of each test file give its full command.

| Folder | What it tests | How to run it |
|---|---|---|
| [unit/](unit/README.md) | The Tcl language and the built-in commands | `zig build tcl-tests` |
| [jit/](jit/README.md) | The JIT gives the same results as the interpreter | `./dev check run jit-diff` |
| `mem/` | Loops whose memory use must stay flat | With `jit-diff`, and `tests/web/wasm-mem.mjs` |
| `point/` | Point procs compiled to WebAssembly | `./dev check run wasm-point` |
| `thread/` | Threads, pools, shared variables, and agents | `ztcl --allow file,channels,exec,env --tclsh tools/suite/thread-tests.tcl` |
| `stdlib/` | The modules for CSV, JSON, and coding agents | `ztcl tests/stdlib/csv.test`; see the top of each file |
| `template/` | `ztcl::template` | `./dev check run template` |
| `lsp/` | The editor server, `ztcl lsp` | `ztcl --allow file,channels,exec --tclsh tests/lsp/lsp.tcl` |
| `init/` | The files that `ztcl init` must write | `zig build test` compares them |
| `api/` | Expected results of random calls of each command | `./dev check run api-fuzz` |
| `html5lib/` | The HTML parser, with data from outside projects ([origin](html5lib/README.md)) | `zig build html-test` |
| `capi/` | The C API of ztcl, `ztcl.h` | `./dev check run bindings` |
| `cext/` | C packages for Tcl, loaded in ztcl and in tclsh | `./dev check run cext` |
| `libztcl/` | The library that replaces libtcl | `./dev check run libztcl` |
| `wasm/` | Programs in C, Zig, and Go in the WebAssembly runtime | `./dev check run wasm-engine` |
| `web/` | ztcl as WebAssembly, in Node.js and in a browser | `./dev check run wasm-web`, and the other checks of the area wasm |
| `avr/` | Scripts compiled for Arduino boards | `./dev check run avr` |
| `c64/` | Scripts compiled for the Commodore 64 and 128 | `ztcl --allow file,channels,interp,package --tclsh tests/c64/run.tcl` |
| `tclos/` | The boot of the Tcl OS in QEMU | `./dev check run tclos` |
| `ios/` | The library in an iOS Simulator | `tests/ios-sim.tcl`, on macOS with Xcode |
| `speech/` | Speech to text; needs a model folder | See the top of each file |
| `llm/` | An agent with a real local model | `tools/test/agent-llm.tcl` |
| `dev/` | The tools that land changes | `./dev check run lander gate queue coord sep` |
| `claude/` | The hook that blocks forbidden commands of an AI agent | `./dev check run guard` |

The scripts at the top of this folder test one tool or one set of pages each, such as `debug-examples.tcl`, `usecases.tcl`, and `site.tcl`.

## What to watch out for

- The tests stay offline. A test that needs a server starts its own on the local machine.
- A file with the end `.out` or `.want` is an expected output. Many come from the original Tcl. Do not replace one with the output of ztcl to make a test pass.
- `init/library/README.md` and `init/tool/README.md` are expected output too. The template is in `src/cli/init/`, and a change there needs the same change here.
- Many runners read all files of a folder, so a new file runs with no list to update.
- The test suite of Tcl itself is not in this repository. `./dev suite run` downloads it. Its pass counts must not drop.

## Read more

- [Testing and benchmarks](../docs/dev/testing.md): each test tool and what it proves
- [The dev tool](../docs/dev/dev-tool.md): the checks
- [The test tools](../tools/README.md): the runners
