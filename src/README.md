# `src`: the map

This folder has all the Zig code of ztcl: the Tcl interpreter, its commands, the JIT, the C API, the `ztcl` program, and the built-in modules. Large parts have a folder. The other files are loose in `src/`, and the [second table](#the-loose-files) puts them in groups.

## How it works

The path of `puts [string length hello]` from an embedder:

1. The embedder imports `ztcl.zig`, calls `Interp.init`, and calls `Interp.eval` with the text ([`interp/`](interp/README.md)).
2. `parse.zig` makes a `Script`: commands, words, and parts. `scan.zig` has the rules of braces, quotes, and brackets.
3. A script that runs one time runs command by command in `interp/eval.zig`. A proc body, a loop, and a script that runs again compile to bytecode in `vm.zig`, and `run` in the same file executes it.
4. The JIT makes machine code from the bytecode of a proc that has a loop or runs again ([`jit/`](jit/README.md)).
5. `puts` and `string` are native commands: Zig functions that `cmds.zig` registers. Each one gets the interpreter and its words as `Value`s (`value.zig`), and gives a `Value` or an error.

A command that reaches the host, such as `open` or `socket`, exists only after the embedder turns on its capability. `caps.zig` lists the capabilities, and `allowCommands` in `interp/setup.zig` registers the commands of each one.

## Where to look

| To change | Open |
|---|---|
| A list, string, or dict command | `listcmd.zig`, `stringcmd.zig`, `dict.zig` |
| How a script parses | `parse.zig` and `scan.zig`, or `expr.zig` for an expression |
| How a command compiles, or an instruction | `vm.zig` |
| What a value is, or its string form | `value.zig` |
| A capability, or a new one | `caps.zig`, then `allowCommands` in `interp/setup.zig` |
| A command of files, sockets, or processes | `filecmd.zig`, `sock.zig`, `proc.zig` |
| The Zig API of an embedder | `ztcl.zig` and `interp/interp.zig` |
| The `ztcl` program | [`cli/`](cli/README.md) |
| The list of built-in modules | `modules.zig` |

## The folders

| Folders | What they have |
|---|---|
| [`interp/`](interp/README.md), [`jit/`](jit/README.md) | The interpreter, and the compiler to machine code. |
| [`cli/`](cli/README.md), [`shell/`](shell/README.md), `tui/` | The `ztcl` program, its interactive shell, and the widgets for a terminal. |
| [`api/`](api/README.md), [`cext/`](cext/README.md) | The models of the C APIs of ztcl, and the C API of Tcl for C packages. |
| [`lib/`](lib/README.md) | Library packages in Tcl, such as `http`. |
| [`wasmrt/`](wasmrt/README.md), `wasm_aot/`, `wasi/`, `web/` | The WebAssembly engine, procs compiled to WebAssembly, WASI 0.3, and the Tcl wrappers of the Web APIs. |
| [`vm/`](vm/README.md), [`uk/`](uk/README.md) | Linux guests in a virtual machine, and ztcl with no operating system. |
| [`aio/`](aio/README.md), `h2/`, `stdlib/http1/`, `tls/`, `crypto/`, `cloud/` | The network libraries. |
| `json/`, `csv/`, `html/`, `markdown/`, `template/`, `text/`, `search/`, `sqlite/` | The modules for data and text. |
| `pdf/`, `typeset/`, `image/`, `screen/` | PDF files, page layout, disk images for boot, and screenshots. |
| `tensor/`, `speech/`, `audio/`, `libm/` | Tensors, speech to text, sound, and the math functions that give the same bits on each host. |
| `subset/`, `avr/`, `m6502/`, `qpu/` | The compilers of a small subset of Tcl, for AVR boards, the 6502, and the GPU of the Raspberry Pi. |
| `encdata/`, `tzdata/`, `testdata/`, `serial_testdata/`, `vmimage_fixtures/` | Data that the build or a test embeds. |

## The loose files

| Group | Start with | Files |
|---|---|---|
| Roots of a library or a program | `ztcl.zig` | `ztcl.zig` (Zig), `capi.zig` (C), `wasm.zig`, `enclave_core.zig`, `libspeech.zig`, `tclos.zig`, `unikernel.zig` |
| Roots of the C API of Tcl | `libztcl.zig` | `libztcl.zig`, `libtcl.zig`, `libtommath.zig`, `tclstub.zig`, `cext_stubs.zig`, `wasm_cext.zig` |
| Values and numbers | `value.zig` | `value.zig`, `scalar.zig`, `bigint.zig`, `noise.zig` |
| Parser and expressions | `parse.zig` | `parse.zig`, `scan.zig`, `expr.zig`, `expr_diag.zig` |
| Bytecode and compiled code | `vm.zig` | `vm.zig`, `vm_switch.zig`, `jit.zig`, `codestore.zig`, `proctmpl.zig` |
| Memory | `heap.zig` | `heap.zig`, `pagepool.zig`, `gc.zig`, `gccmd.zig`, `compact.zig`, `procmem.zig` |
| Interpreter features | `ns.zig` | `ns.zig`, `nsended.zig`, `trace.zig`, `coro.zig`, `infoframe.zig`, `builtinens*.zig` |
| Capabilities and build features | `caps.zig` | `caps.zig`, `features.zig`, `features_table.zig` |
| Commands of the language | `cmds.zig` | `cmds.zig`, `listcmd.zig`, `listsort.zig`, `stringcmd.zig`, `dict.zig`, `format.zig`, `regex.zig`, `oo.zig`, `mathns.zig`, `math9.zig`, `tcl9.zig`, `extra.zig` (`array` and others), `more.zig` (`lset`, `lsort`, `binary`, `scan`) |
| Child interpreters | `child.zig` | `child.zig`, `childsafe.zig`, `interplimit.zig` |
| Commands made from an API model | `model.zig` | `model.zig`, `tclcommand.zig` |
| Packages and modules | `pkg.zig` | `pkg.zig`, `modules.zig`, `tcllib.zig`, `library.tcl`, `httpmod.zig`, `native_ext.zig`, `hello.zig` (test modules) |
| Modules with no folder | the file of the module | `agent.*`, `ai.*`, `codetools.*`, `codeclaude.tcl`, `disasm.zig`, `vt.zig` |
| Unicode and byte scans | `ucd.zig` | `ucd*.zig`, `unorm.zig`, `bytescan.zig` |
| Compression and zip | `zlib.zig` | `zlib.zig`, `inflate.zig`, `deflate.zig`, `zipread.zig`, `zipwrite.zig` |
| Channels and encodings | `chan.zig` | `chan.zig`, `chanrefl.zig`, `chanxform.zig`, `serial.zig`, `enc.zig`, `encuni.zig`, `encdata.zig` |
| Files | `fsroot.zig` | `fsroot*.zig`, `filecmd.zig`, `fileattr.zig`, `macattr.zig`, `filesync.zig`, `memfs.zig`, `vfs.zig`, `watch*.zig`, `appdata.zig` |
| Sockets and names | `sock.zig` | `sock.zig`, `udp.zig`, `dns.zig`, `dnscmd.zig`, `dnsjob.zig`, `localsock*.zig` |
| Processes and terminals | `proc.zig` | `proc.zig`, `proc_common.zig`, `proc_windows.zig`, `pty*.zig` |
| Events and time | `event.zig` | `event.zig`, `clock.zig`, `clockfree.zig`, `hostclock.zig`, `timecmd.zig`, `msgcat.tcl`, `tzdata.zig`, `winzone.zig` |
| System calls | `sys.zig` | `sys.zig`, `sys_*.zig`, `procio.zig`, `hostplatform.zig`, `envshare.zig`, `winthread.zig` |
| Desktop and system commands | `launch.zig` | `launch.zig`, `notify*.zig`, `sysinfo*.zig`, `linux.zig`, `service.zig`, `dbus*.zig`, `mac.zig`, `dde.zig`, `wincred.zig`, `winfolder.zig`, `winreg.zig` |
| Phone and device commands | `device.zig` | `device.zig`, `device_fake.zig`, `services.zig`, `dnssd_*.zig`, `location.zig`, `motion.zig`, `audio.zig` |
| Threads | `thread.zig` | `thread.zig`, `threadcmd.zig`, `thread_share.zig`, `tpool.zig`, `tsv.zig`, `tsync.zig`, `tchan.zig`, `limitflags.zig` |
| Isolated threads | `isothread.zig` | `isothread.zig`, `isoproto.zig`, `isobroker.zig`, `isovm.zig`, `isouk.zig`, `isolate_*.zig` |
| Linux guests, `ztcl::vm` | `microvm.zig` | `microvm.zig`, `kvm.zig`, `whp.zig`, `vz.zig`, `vmagent.zig`, `vmexec.zig`, `vmpty.zig`, `vmrelay.zig`, `vmimage.zig`, `vmstore.zig` |
| The WebAssembly build | `wasm.zig` | `wasm_shell.zig`, `wasmbundle.zig`, `wasmfiles.zig`, `wasmdom.zig`, `wasmweb.zig`, `webasync.zig`, `webthread.zig` |
| WebAssembly writers | `wasm_out.zig` | `wasm_out.zig`, `wasm_link.zig` |
| Roots of the tools of the WebAssembly engine | `wasmrt/` | `wasm_spec.zig`, `wasm_bench.zig`, `wasm_fuzz.zig` |
| Point procs | `point.zig` | `point.zig`, `point_rt.zig`, `point_wasm.zig`, `point_fuzz.zig` |
| Debugger and meters | `debug.zig` | `debug.zig`, `debugmcp.zig`, `dap.zig`, `lsp.zig`, `probe.zig`, `tape.zig`, `observe.zig`, `observehook.zig`, `meter.zig`, `metercmd.zig` |
| Tests | `tests.zig` | `tests.zig`, `*_tests.zig`, `testkit.zig` (helpers), `testhost.zig` (runs `tests/unit/`), `dns_fuzz.zig` |

## What to watch out for

- `vm.zig` is the bytecode of Tcl. The folder `vm/` is virtual machines. They share only the name.
- `scan.zig` is the scanner of the Tcl language. The command `scan` is in `more.zig`.
- Some files are at the top of `src/` only because Zig lets a module import no file above its root file. The small `wasm_spec.zig` is an example.
- A file for one operating system, such as `fsroot_windows.zig`, is behind an interface file, such as `fsroot.zig`. Import the interface.
- The layout in [architecture.md](../docs/dev/architecture.md) is a target. Many of its folders do not exist yet.
- A new file needs an area in `tools/build/modmap.areas`, a `//!` comment that explains it, and the copyright and SPDX lines.
- Some tables come from a tool, such as `ucd_case.zig`, `ucd_norm.zig`, and `builtinens_table.zig`. The top of the file names the tool. Do not edit them by hand. [generated.md](../docs/dev/generated.md) has the reason for most of them.

## How to test it

`zig build test` runs the unit tests and the Tcl cases of `tests/unit/`. `./dev suite run` runs the core files of the Tcl 9.1 test suite. Write a test of a script as a Tcl case in `tests/unit/`.

## More

- [design.md](../docs/dev/design.md): how the interpreter works, and its rules.
- [architecture.md](../docs/dev/architecture.md): the areas, which area can import which, and where a new feature goes.
- [testing.md](../docs/dev/testing.md) and [tests-in-tcl.md](../docs/dev/tests-in-tcl.md): the tests.
- [embedding.md](../docs/embedding.md): ztcl in a Zig program.
