# C package tools

The checks of C packages for Tcl 8.6 (`load`), and the tools of the stubs tables. A `ztcl` program loads C packages only in a build with `-Dcext=true`. [docs/dev/cext.md](../../docs/dev/cext.md) describes the work. The tools use `tools/lib/cext.tcl`.

| Tool | What it does | Usage |
|---|---|---|
| `check.tcl` | Builds each test package of `tests/cext/` and runs each test script on tclsh and on ztcl. The two outputs must be equal. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/check.tcl [ZTCL] [NAME...]` |
| `engine-check.tcl` | The same packages built for wasm32-wasi, loaded by the native ztcl through `ztcl::wasm package`. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/engine-check.tcl [NAME...]` |
| `wasm-check.tcl` | The same packages built for wasm32-wasi, run on `ztcl-host.wasm` in Node.js. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/wasm-check.tcl [NAME...]` |
| `stubs.tcl` | Writes `src/cext/slots.zig`: the slots of the four stubs tables of Tcl 8.6. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/stubs.tcl TCL_SRC > src/cext/slots.zig` |
| `coverage.tcl` | Writes the coverage table of the stubs tables into `docs/dev/cext.md`. `--check` fails when the page is old. | `zig-out/bin/ztcl --allow file,channels --tclsh tools/cext/coverage.tcl ?--check?` |
| `corpus.tcl` | Downloads the corpus of Tcl C packages, checks the hash of each archive, and counts the slots that each package uses. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/corpus.tcl [DIR]` |
| `corpus-count.tcl` | Counts the stubs slots that each package of a corpus names, through the C preprocessor. | `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/cext/corpus-count.tcl TCL_SRC PKG_DIR... > counts.tsv` |

The end of `coverage.tcl --check`:

```text
public: native 531 of 630, WebAssembly 468 of 630
```

The other tools were not run here. The checks need a build with `-Dcext=true`, the headers of the tclsh of the host, and for the wasm checks the stub library (`zig build cext-stubs`) and Node.js. The checks `cext`, `cext-engine`, and `cext-wasm` of `./dev check` run them.
