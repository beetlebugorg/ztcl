# libztcl: ztcl as libtcl8.6

libztcl is a shared library with the C API of Tcl. It targets Tcl 9.1 by default, and `-Dtcl-api=8.6` builds the library of Tcl 8.6. A program or an extension that you build for Tcl builds against libztcl and runs its Tcl on ztcl. A program that already links libtcl8.6 also runs on libztcl with no new build.

libztcl is experimental. No level of it has each function of its Tcl release yet. A call of a missing function writes the name of the function to the standard error and stops the program. [What is different](#what-is-different) has the list.

## Compile against ztcl

```sh
zig build libztcl -Doptimize=ReleaseFast --prefix "$HOME/ztcl"
export PKG_CONFIG_PATH="$HOME/ztcl/lib/pkgconfig"
cc app.c $(pkg-config --cflags --libs tcl) -Wl,-rpath,"$HOME/ztcl/lib"
```

The release archives `libztcl-VERSION-TARGET.tar.gz` have the same files.

The default build is the library of Tcl 9.1: `libtcl9.1.so`, `libtcl9.1.dylib`, or `tcl91.dll`, the stub library `libtclstub.a` (`tclstub.lib` on Windows), the headers of Tcl 9.1 in `include/tcl9.1/` and `include/`, and a `tclConfig.sh` of 9.1. `-Dtcl-api=8.6` builds the kit of Tcl 8.6 of the table below, and the release ships both. `-Dtcl-api=9.0` builds the library and the kit of 9.0: `libtcl9.0.so`, `libtclstub.a`, the headers of Tcl 9.0.4 in `include/tcl9.0/` and `include/`, and a `tclConfig.sh` of 9.0. The C API of Tcl 9 is not complete yet (ztcl#1904). Extract an archive and use its folder as the prefix.

## Build each level

One library has the C API of one level. A program loads the library of the level that it was compiled for. `zig build libztcl-all` builds the three levels in one call:

```sh
zig build libztcl-all -Doptimize=ReleaseFast --prefix "$HOME/ztcl"
```

Each level has a folder of its own in the prefix, because the headers, `tclConfig.sh`, and `tcl.pc` have the same names at each level:

| Folder | What it has | In the release |
|---|---|---|
| `tcl8.6/` | The SDK of Tcl 8.6 | `libztcl8.6-VERSION-TARGET.tar.gz` |
| `tcl9.0/` | The SDK of Tcl 9.0 | No |
| `tcl9.1/` | The SDK of Tcl 9.1 | `libztcl-VERSION-TARGET.tar.gz` |

Use one of the folders as the prefix, for example `PKG_CONFIG_PATH="$HOME/ztcl/tcl9.1/lib/pkgconfig"`. With `-Dkit-prefix=DIR`, the `tclConfig.sh` of a level names `DIR/tcl8.6`, `DIR/tcl9.0`, or `DIR/tcl9.1`.

## The SDK

`zig build libztcl --prefix PREFIX` installs these files:

| File | What it is |
|---|---|
| `lib/libtcl8.6.so` (Linux), `lib/libtcl8.6.dylib` (macOS), `bin/tcl86t.dll` with `lib/tcl86t.lib` (Windows) | The library. The SONAME is `libtcl8.6.so`. The install name is `@rpath/libtcl8.6.dylib`. On Windows the names are those of a Tcl 8.6 with threads: link `-ltcl86t`, and put `tcl86t.dll` next to the program or in `PATH`. |
| `lib/libtclstub8.6.a`, `lib/tclstub86.lib` (Windows) | The stub library for extensions built with `-DUSE_TCL_STUBS`. |
| `include/tcl8.6/` and `include/` | The public headers of Tcl 8.6.16: `tcl.h`, `tclDecls.h`, `tclPlatDecls.h`, `tclTomMath.h`, and `tclTomMathDecls.h`. Some systems put them in `include/tcl8.6` and others in `include`, so the SDK has them in both. |
| `lib/tclConfig.sh` | The variables of Tcl for TEA: `configure --with-tcl=PREFIX/lib`. |
| `lib/pkgconfig/tcl.pc`, `lib/pkgconfig/ztcl.pc` | The files of `pkg-config`. The two give the same flags. |
| `share/doc/libztcl/tcl-license.txt` | The license of the headers. |

The headers are the files of Tcl 8.6.16 with no change. They have the license of Tcl (BSD style). The other files of the SDK are new code of ztcl.

The `.pc` files find the prefix from their own folder, so you can move the SDK. `tclConfig.sh` uses the folder in `TCL_BIN_DIR` when it is set, as TEA sets it. Else it uses the prefix of `-Dkit-prefix` (default `/usr/local`).

## Embed Tcl in a program

Use the API of Tcl 8.6 and link `-ltcl8.6`:

```c
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *interp = Tcl_CreateInterp();
    Tcl_Init(interp);
    int code = Tcl_Eval(interp, "puts [expr {6 * 7}]");
    Tcl_DeleteInterp(interp);
    return code;
}
```

An interp of `Tcl_CreateInterp` has the full power of the user, as in Tcl: files, `exec`, sockets, and the environment. It has no memory limit and no compute limit.

To run a program that links libtcl8.6 on libztcl, set the library path:

```sh
LD_LIBRARY_PATH="$HOME/ztcl/lib" /usr/bin/tclsh8.6 script.tcl
```

## Build an extension

A stubs extension links `libtclstub8.6.a` and calls `Tcl_InitStubs` in its init function:

```sh
cc -shared -fPIC -DUSE_TCL_STUBS -I"$HOME/ztcl/include/tcl8.6" ext.c -o ext.so -L"$HOME/ztcl/lib" -ltclstub8.6
```

On Windows, in Git Bash with `zig cc`, the extension is a `.dll` and the stub library is `tclstub86`:

```sh
zig cc -shared -DUSE_TCL_STUBS -I"$HOME/ztcl/include/tcl8.6" ext.c -o ext.dll -L"$HOME/ztcl/lib" -ltclstub86
```

A TEA extension reads `lib/tclConfig.sh`: give `./configure --with-tcl="$HOME/ztcl/lib"`. The test `tools/libztcl/kit.tcl` builds an extension with the variables of that file, as TEA does. The extension loads with `load` in a program on libztcl, in the `ztcl` program (with the capability `cext`), and in the tclsh of Tcl 8.6. The stub library of the SDK works with the libtcl8.6 of Tcl too.

## Results with a real server

NaviServer 5.0.3, the maintained fork of AOLserver, builds against the SDK with no change to its source and runs on libztcl. It serves static files and ADP pages with the same output as on Tcl 8.6.16. On a page that does Tcl work (lists, dicts, strings, and a JSON text of 200 records), it serves 2 to 6 times the requests per second of the same server on Tcl. On static files and small pages, the two are close. The server on libztcl uses about 9 times the memory. [docs/dev/libztcl.md](dev/libztcl.md#the-page-load-benchmark) has the numbers and the steps.

## What is different

The headers of Tcl describe the ABI of libztcl, with these differences:

- The fields `result` and `freeProc` of `Tcl_Interp` are legacy fields. libztcl sets `result` to an empty string. Use `Tcl_GetStringResult`.
- The bignum functions of `tclTomMath.h` are in the libraries of Tcl 9.0 and 9.1, with the names `TclBN_mp_*` and `mp_*`. The library of 8.6 has only `TclBN_mp_init`, `TclBN_mp_clear`, `TclBN_mp_read_radix`, `TclBN_mp_to_unsigned_bin_n`, and `TclBN_mp_unsigned_bin_size`, the ones that `_tkinter` calls. On Windows they also come in `libtommath.dll`. A package built with the stub libraries of Tcl 9 can call `Tcl_InitStubs` and `Tcl_TomMath_InitStubs` at those levels.
- The functions of TclOO (`tclOO.h`) and the private headers (`tclInt.h`, `tclPort.h`) are not in the SDK.
- Of the notifier functions, libztcl has `Tcl_DoOneEvent`, the timer handlers, the file handlers (not on Windows, as in Tcl), `Tcl_QueueEvent`, `Tcl_ThreadQueueEvent`, `Tcl_ThreadAlert`, `Tcl_DoWhenIdle`, and `Tcl_CancelIdleCall`. `Tcl_ServiceEvent`, and the event sources are not in libztcl yet.
- There is no Windows build yet: Zig 0.17 has no `VaList` with LLVM on x86-64 Windows. On arm64 Linux, where Zig 0.17 has no C variadic functions, the variadic functions of the API (`Tcl_AppendResult`, `Tcl_Panic`, `Tcl_ObjPrintf`, and the others) are entry points of ztcl with the `va_list` of AAPCS64 (`src/cext/va.zig`).

[The Tcl C API](capi/README.md) has the functions with an example of each, checked on Tcl and on libztcl. [docs/dev/libztcl.md](dev/libztcl.md) has the internals, the list of missing functions, and the programs that were tested.
