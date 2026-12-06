# Shared helpers

Tcl helpers that the tools load with `source`. Most of them run in ztcl and in tclsh 8.6. A tool in a folder of `tools/` loads a helper with a path from its own file:

```tcl
source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
```

| File | What it has | Capabilities |
|---|---|---|
| `run.tcl` | Start a program and get its output and status, temp folders, and the cleanup at the end. | file, channels, exec, and env for `run::tmpdir` |
| `fetch.tcl` | The SHA-256 of a file, a download with curl, a tar unpack, and `fetch::root`, the folder of the repository. | file, channels, exec |
| `measure.tcl` | The CPU time, the wall time, and the user instructions of a command, for the benchmarks. | file, channels, exec, clock |
| `inflate.tcl` | Inflate (RFC 1951) in Tcl, for a `ztcl` program with no zlib command. It is slow, for small files only. | none |
| `serve.tcl` | A static file server on the loopback address, for the browser tests. | file, channels, socket, event |
| `webtest.tcl` | The helpers of the browser tests of the wasm builds (`tests/web/*.tcl`). | file, channels, socket, package, clock, event, exec |
| `cext.tcl` | The helpers of the C package checks of `tools/cext/`. Load it after `run.tcl`. | file, channels, exec, env |
| `vmg.tcl` | The helpers of the tools of `tools/vm-guest/`. Load it after `run.tcl`. | file, channels, exec, env |

These files are libraries, so they have no output of their own.
