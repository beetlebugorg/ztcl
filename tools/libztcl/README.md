# libztcl tools

The checks and benchmarks of libztcl, the C library with the API of Tcl 8.6 ([docs/libztcl.md](../../docs/libztcl.md)). Build the library with `zig build libztcl` first. `api.tcl`, `exports.tcl`, and `size9.tcl` build it themselves. The check `libztcl` of `./dev check` runs `check.tcl`, `tclsh.tcl`, and `kit.tcl`.

| Tool | What it does | Usage |
|---|---|---|
| `check.tcl` | Builds `tests/libztcl/embed.c` against the libtcl8.6 of the host and against libztcl, and compares the output and the exit code of each case. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/check.tcl [LIBDIR]` |
| `tclsh.tcl` | Builds the tclsh of Tcl 8.6.16 against both libraries, and runs scripts on both. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/tclsh.tcl [LIBDIR] [SCRIPT...]` |
| `kit.tcl` | Checks the development kit of libztcl under PREFIX: a TEA extension builds and loads against it. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl PREFIX [ZTCL]` |
| `needs.tcl` | Lists the Tcl functions that a program or a shared library imports and that libztcl does not have. | `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/libztcl/needs.tcl FILE...` |
| `api.tcl` | Builds `tests/libztcl/tkapi.c` at one level of the Tcl C API, and compares its imports with the import table of the `_tkinter` of Python and its output with `tkapi.want`. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/api.tcl LEVEL [TCLSRC]` |
| `exports.tcl` | Builds libztcl at each level and checks the exported names. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/exports.tcl [ZIG]` |
| `size9.tcl` | Builds libztcl at each level, and runs the C tests of the sizes of Tcl 9, the bignum functions, the events, and the limits. `TCL9_SRC`, the folder of a Tcl 9.0 source release, adds a package with the stub libraries of Tcl 9. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/size9.tcl [ZIG]` |
| `levels.tcl` | The shared helpers of the three tools above. | Loaded with `source`. |
| `naviserver.tcl` | The page-load benchmark of libztcl with NaviServer: `build` makes two servers, `bench` measures them. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/naviserver.tcl build TARBALL KIT OUT` |
| `httpload.zig` | A small HTTP load generator for `naviserver.tcl bench`. | Built by `naviserver.tcl`. |

Not run here: each tool needs a build of libztcl and the development files of the Tcl of the host. Each check prints one line for each case and exits with 1 when the outputs differ.
