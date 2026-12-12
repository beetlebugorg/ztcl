# WebAssembly tools

The tools of the WebAssembly builds: the WASI runner and its tests, the pass after the link, and the generators of bindings. The size report of a module is `tools/bench/wasm-size.tcl`. The fuzzer of procs compiled to wasm is `tools/fuzz/wasm-aot-fuzz.tcl`.

## wasi-run.tcl

Runs `zig-out/bin/ztcl.wasm` under wasmtime with the arguments of `zig-out/bin/ztcl`. The file is executable, so it can be the `ztcl` program of the suite under WASI. The current folder is the preopen `/`.

```sh
zig build -Dtarget=wasm32-wasi
./dev suite run -runner tools/wasm/wasi-run.tcl
```

Not run here: it needs the WASI build. Its output is the output of the script.

## wasi-smoke.tcl

The smoke tests of the WASI build: a script from stdin and from a file, the limits, the commands of each capability, and the root folder. Each test runs through `wasi-run.tcl` and compares the output with the expected text.

```sh
zig build -Dtarget=wasm32-wasi
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/wasm/wasi-smoke.tcl
```

Not run here: it needs the WASI build and wasmtime. The last line is `wasi smoke ok`, or `wasi smoke: N failed`.

## wasi-component.tcl

The tests of the command component of WASI 0.3.2. They check that the component has no import of preview 1 or 0.2, and run scripts under wasmtime: the output, `argv` and `exit`, the errors, the limits, and the capabilities.

```sh
zig build wasi-component
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/wasm/wasi-component.tcl
```

Not run here: it needs the component build, wasm-tools, and wasmtime.

## wasm-validate.tcl

Runs `wasm-tools validate` on each module that the unit tests wrote to `zig-out/wasm-out/`. Run `zig build test` first.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/wasm/wasm-validate.tcl
```

```text
valid: 4 modules
```

## wasm-pack.zig

A pass after the link of a WebAssembly module. It writes each LEB128 number of the code section in its shortest form (issue #294). The linker pads each number that it relocates to 5 bytes. `build.zig` runs the pass on each wasm library. It is not a tool to run by hand.

## witgen/

The generator of the WIT bindings. `witgen WIT NEEDED OUT` reads the `.wit` files of `wit/` and writes the bindings of the functions of `witgen/needed.txt` to OUT. The build makes the bindings in the cache as the module `wasi_p3`; they are not in git (ztcl#2365). `zig build witgen` installs a copy as `zig-out/share/ztcl/p3.zig`.

```sh
zig build witgen
```

Not run here: the check `wasi-bindings` of `./dev check` builds the bindings component.

## webidl/

The generator of the Web IDL table. It reads the `.webidl` files of `webidl/idl/` and writes `web/webidl-table.mjs`, which is not in git (ztcl#2365). `zig build wasm-host` runs it too. The group of a file is its name without `.webidl`.

```sh
zig build webidl
```

Not run here: `zig build test` checks that the table is current.

## wasi-spike/

The check of task 04 of the WASI plan (`docs/dev/wasi-tasks/04-async-abi.md`): a core module of WASI 0.3.2 with no import of preview 1. `-Dwasi-lift=sync` or `callback` picks the lift.

```sh
zig build wasi-spike -Dwasi-lift=sync
```

Not run here: it needs wasm-tools. The check `wasi-p3` of `./dev check` builds it with each lift.
