# `src/lib`: library packages in Tcl

This folder has the packages that a script loads with `package require` and that are written in Tcl. Most of them are packages that Tcl programs expect, such as `http`, `safe`, and `tls`. `ztcl::websocket`, `ztcl::cdp` (control of a Chromium browser), and `ztcl::browser` belong to ztcl.

The build puts the text of each file in the binary. No file is read at run time.

## How it works

The path of `package require http`:

1. `package` is a command of `../pkg.zig`. It looks for a version that the script already has.
2. It then looks in the table of `../tcllib.zig`. Each row has a name, a version, the text of a file of this folder, and the Tcl release that gets it. An interpreter of Tcl 9.1 gets `http.tcl`, and one of Tcl 8.6 gets `http8.tcl`.
3. The text goes in as a `package ifneeded` script, and `package` runs it. The script makes the commands, such as `http::geturl`, and calls `package provide`.

## Where to look

| To change | Open |
|---|---|
| `http::geturl` | `http.tcl` for Tcl 9.1, and `http8.tcl` for Tcl 8.6 |
| Safe interpreters (`safe::interpCreate`) | `safe.tcl` |
| `tls::socket` and `tls::import` | `tls.tcl`, a layer over the module `ztcl::tls` in `../tls/` |
| WebSocket connections | `websocket.tcl` |
| Browser tests | `browser.tcl`, on `cdp.tcl`, on `websocket.tcl` |
| The version of a package, or a new package | The table of `../tcllib.zig` |
| `auto_path`, `auto_load`, and `history` | `../library.tcl` |

## What to watch out for

- The table needs the capability `package`. A package can need more: `http.tcl` opens a socket and waits for its events with `fileevent`, which are the capabilities `socket` and `event`.
- The version is in the table and in the `package provide` of the file. Change both.
- `http.tcl` and `http8.tcl` are two files. A fix in one can be necessary in the other.
- `websocket.tcl` is also in the web build, through `../wasmweb.zig`. `http.tcl` is also in `../httpmod.zig`, for a board with no files.
- `registry.tcl`, `tclregistry.tcl`, and `dde.tcl` are small: the commands are Zig code in `../winreg.zig` and `../dde.zig`, for Windows.
- The top of each file names its source. `http.tcl` is new code that follows the manual page, and parts of `safe.tcl` follow `library/safe.tcl` of Tcl. Do not copy text from another package without a check of its license.

## How to test it

The packages of Tcl use the test files of Tcl:

```sh
./dev suite run http.test safe.test
```

`../tls_package_tests.zig` and `../websocket_package_tests.zig` run in `zig build test`. `./dev check run cdp browser browser-dsl` runs `tests/cdp-smoke.tcl`, `tests/browser-smoke.tcl`, and `tests/browser-dsl.tcl` with a real Chromium.

## More

- [websocket.md](../../docs/modules/websocket.md), [cdp.md](../../docs/modules/cdp.md), and [browser.md](../../docs/modules/browser.md): the packages of ztcl.
- [tls.md](../../docs/tls.md): TLS, and https in the `http` package.
