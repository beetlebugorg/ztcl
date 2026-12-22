# libztcl tools

The checks and benchmarks of libztcl, the C library with the API of Tcl 8.6 ([docs/libztcl.md](../../docs/libztcl.md)). Build the library with `zig build libztcl` first. The check `libztcl` of `./dev check` runs `check.tcl`, `tclsh.tcl`, `kit.tcl`, and `levels.tcl`.

| Tool | What it does | Usage |
|---|---|---|
| `check.tcl` | Builds `tests/libztcl/embed.c` against the libtcl8.6 of the host and against libztcl, and compares the output and the exit code of each case. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/check.tcl [LIBDIR]` |
| `tclsh.tcl` | Builds the tclsh of Tcl 8.6.16 against both libraries, and runs scripts on both. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/tclsh.tcl [LIBDIR] [SCRIPT...]` |
| `kit.tcl` | Checks the development kit of libztcl under PREFIX: a TEA extension builds and loads against it. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl PREFIX [ZTCL]` |
| `levels.tcl` | Checks the library of each level under PREFIX, the prefix of `zig build libztcl-all`: `tests/libztcl/level.c`, built with the headers of the level, runs on it. 9.0 has no headers in the source tree, so its line is a skip. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/levels.tcl PREFIX` |
| `needs.tcl` | Lists the Tcl functions that a program or a shared library imports and that libztcl does not have. | `zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/libztcl/needs.tcl FILE...` |
| `naviserver.tcl` | The page-load benchmark of libztcl with NaviServer: `build` makes two servers, `bench` measures them. | `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/naviserver.tcl build TARBALL KIT OUT` |
| `httpload.zig` | A small HTTP load generator for `naviserver.tcl bench`. | Built by `naviserver.tcl`. |

Not run here: each tool needs a build of libztcl and the development files of the Tcl of the host. Each check prints one line for each case and exits with 1 when the outputs differ.
