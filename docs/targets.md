# Targets

This page lists each target of ztcl. For each target it gives what `ztcl build` makes, the JIT, the features that differ, the known limits, and how CI checks it. The check `targets` of `./dev check` checks that the page lists each target of `zig build runtimes` and each target with a JIT.

## The native targets

`ztcl build --target TARGET` copies the runtime of the target and adds the payload. [Build a program](build.md) tells how. Each host builds the binary of each target, with no Zig toolchain. The sizes are the runtimes of `zig build runtimes` on main, on 2026-11-26.

| Target | Runtime | JIT | `coroutine` | `exec` and `ztcl::pty` | `ztcl::watch` |
|---|---|---|---|---|---|
| `x86_64-linux` | 2,494,256 bytes | tier 1 and tier 2 | yes | yes | yes |
| `aarch64-linux` | 2,014,696 bytes | tier 1 and tier 2 | yes | yes | yes |
| `x86_64-macos` | 2,292,412 bytes | no | no | yes | yes |
| `aarch64-macos` | 2,256,584 bytes | tier 1 and tier 2 | yes | yes | yes |
| `x86_64-windows` | 2,691,584 bytes | tier 1 and tier 2 | yes | yes | yes |
| `aarch64-windows` | 2,144,256 bytes | no | no | yes | yes |

- **JIT**: tier 1 compiles the bytecode of a proc, and tier 2 compiles a hot loop. [The JIT](jit.md) has the details. The JIT is on by default. On a target with no JIT, `--no-jit` has no effect, and `enableJit` returns false. `ztcl build --aot` compiles the procs at build time on some targets: see "Code compiled ahead of time" below.
- **`coroutine`**: on a target with no coroutines, `coroutine` gives the error `coroutine is not available on this target`.
- **`exec` and `ztcl::pty`**: [Run programs](processes.md) and [`ztcl::pty`](modules/pty.md) list the differences of Linux, macOS, and Windows.
- **`ztcl::watch`**: Linux has inotify, macOS has an FSEvents stream, and Windows has `ReadDirectoryChangesW`. [`ztcl::watch`](modules/watch.md#platforms) has the details.
- **Serial ports**: `open` of a serial port gives a channel on Linux (`/dev/ttyUSB0`), macOS (`/dev/cu.usbserial-1410`), and Windows (`COM3`), with the options `-mode`, `-handshake`, `-xchar`, `-ttycontrol`, `-ttystatus`, and `-queue` of `fconfigure`. A port needs the capability `file`, and a Windows port needs host mode. The unit tests check Linux against a pseudo-terminal. The macOS and Windows code compiles in CI and has no run there yet.
- **Isolated threads**: the level `process` of `thread::create -isolation` runs on Linux, macOS, and Windows. [Isolated threads](isolation.md) has the sandbox of each system.
- **The JIT on x86-64 Windows**: the machine code is the code of x86-64 Linux, and each call between Zig and that code uses the System V ABI, so the machine code keeps one calling convention. The region registers each function in a growable function table, so an exception and a debugger walk through JIT frames.
- **`ztcl::open` and `ztcl::notify`**: these modules use the system on macOS, Windows, and Linux: on Linux the OpenURI portal or `xdg-open`, and the notification service of freedesktop, both on the D-Bus session bus. [`ztcl::open`](modules/open.md) and [`ztcl::notify`](modules/notify.md) have the tables.
- **arm64 Windows**: the system layer of ztcl (`src/sys.zig`), the files, the channels, `exec`, `ztcl::pty`, `ztcl::watch`, and the serial ports use the code of x86-64 Windows, which calls the API of Windows only. It has no JIT and no coroutines. CI builds it and does not run it, so its tests have no run yet.

### Signing

A binary for macOS has an ad hoc code signature from `ztcl build`. A binary for Windows has no signature. [Build a program](build.md#macos-and-windows) has the commands for a release signature.

## Code compiled ahead of time

| Target | State | Limits |
|---|---|---|
| `wasm32` | `ztcl compile --wasm` compiles the procs of a script into a module. [WebAssembly](webassembly.md#compile-procs-to-webassembly) tells how. | A proc that a script makes from a computed string runs in the interpreter. Coroutines are not in the WebAssembly build. |
| `x86_64-linux`, `aarch64-linux`, `aarch64-macos` | `ztcl build --aot` puts the tier 1 code of the procs in the code region of the runtime, so the program needs no executable memory at run time. [Compiled code](build.md#compiled-code) tells how. | The runtime is a build of `zig build -Daot-region` for the system and the CPU of the host that runs `ztcl build`. A proc that a script makes from a computed string runs in the interpreter. |
| `x86_64-windows` | Planned | |
| AVR (ATmega2560, ATmega328P, and ATmega1284P) | `ztcl avr build` compiles a script to a HEX file for a board, and `ztcl firmware` uploads it. [`ztcl::avr`](modules/avr.md) tells how. | The script is in a subset of Tcl. The board runs the machine code with no interpreter, so it has no `eval`, `exec`, files, or sockets. |
| Cortex-M and 32-bit RISC-V | Planned (issue [#9](https://github.com/beetlebugorg/ztcl/issues/9)) | |

Except on AVR, the output, the errors, and the count of compute units of compiled code are the same as in the interpreter. `ztcl::avr` has its own rules for integers and errors.

## WebAssembly

| Build | What it is | JIT | `coroutine` | Host commands |
|---|---|---|---|---|
| `ztcl.wasm` | The library for the browser and Node.js | no | no | none |
| `ztcl-threads.wasm` | The library with shared threads | no | no | none |
| `ztcl-shell.wasm` | The library with the shell, for this site | no | no | none |
| `ztcl-host.wasm` | The library with `clock` and `dom`, which the page turns on | no | no | `clock` and `dom` after a call of the page |
| `wasm32-wasi` | The `ztcl` program for a WASI runtime | no | no | files in the folders of the runtime |

- WebAssembly has no JIT and no coroutines. [WebAssembly](webassembly.md) lists the commands of each build.
- `ztcl-threads.wasm` has no `ztcl::vt`.
- `ztcl build` has no WebAssembly target. A program for the web uses `ztcl.wasm` and its scripts.

## Android

| Target | What `zig build` makes | JIT | `coroutine` |
|---|---|---|---|
| `aarch64-linux-android` | the `ztcl` program, `libtcl8.6.so`, and the unit tests as a program | tier 1 and tier 2 | yes |
| `x86_64-linux-android` | the same | tier 1 and tier 2 | yes |

A build needs the NDK in `ANDROID_NDK_HOME`. `ztcl build` has no Android target. [Android](android.md) has the commands, the JIT, and the runs in the emulator.

## How CI checks each target

| Target | Each pull request | The full run, every 6 hours on main |
|---|---|---|
| `x86_64-linux` | the unit tests, the Tcl suite, `ztcl build` and a run of the binary | the same |
| `aarch64-linux` | `ztcl build` from Linux, and a run under qemu. On an arm64 Linux runner: the unit tests, `tools/jit/jit-diff.tcl`, and the JIT fuzzer | the same |
| `x86_64-macos` | `ztcl build` from Linux, with no run | the unit tests on an Intel Mac |
| `aarch64-macos` | `ztcl build` from Linux, with no run | the unit tests, the JIT tests, and `ztcl build` with a run and the signature |
| `x86_64-windows` | `ztcl build` from Linux, with no run | the unit tests, and `ztcl build` with a run |
| `aarch64-windows` | `ztcl build` from Linux, with no run | not checked |
| WebAssembly | the tests of `ztcl.wasm`, `ztcl-shell.wasm`, and `ztcl-host.wasm` in Node.js | the same |
| `wasm32-wasi` | the build, and a smoke test in wasmtime | the same |
| `aarch64-linux-android`, `x86_64-linux-android` | the build of each binary with the NDK, and a check of the alignment of 16 KiB and of the link to bionic, with no run | the same |

## Later targets

- riscv64 (issue #8), and Cortex-M and 32-bit RISC-V for microcontrollers (issue #9), are plans. They have no runtime yet.
