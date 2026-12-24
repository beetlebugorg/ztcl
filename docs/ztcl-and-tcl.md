# What ztcl adds to Tcl

ztcl is Tcl. It runs the scripts of tclsh 8.6 and 9.1, and it runs the test suites of both releases: 99.3 % and 98.8 % of the tests that apply pass. It adds the parts that a program needs to ship today: one binary for each platform from one machine, phones, the browser, a compiler to machine code, a large set of built-in modules, bindings for other languages, and a sandbox around each script.

| Feature | ztcl | Where to read |
|---|---|---|
| Build a program | `ztcl build` writes one binary with the scripts and files in it, for 6 targets, from one host | [Build a program](build.md), [Projects](projects.md) |
| Phones | A static library for iOS devices and simulators, and builds for Android | [C and iOS](embedding.md#c-and-ios), [Android](android.md) |
| The browser | The same interpreter as WebAssembly, for a browser and Node.js | [WebAssembly](webassembly.md), [Tcl in a web page](dom.md) |
| Machine code | A JIT, and code compiled at build time with `ztcl build --aot` | [The JIT](jit.md), [Compiled code](build.md#compiled-code) |
| Modules | PDF, Markdown, typesetting, tensors on the CPU and the GPU, Linux guests, SQLite, JSON, TLS, WebSocket, agents, speech, a browser driver, and more | [Modules](modules/README.md) |
| Other languages | C, Go, and Rust bindings of the same API | [Programs and SDKs](sdks.md), [C and iOS](embedding.md#c-and-ios) |
| Sandbox | Each capability off by default, limits of compute and memory, and runs that give the same output each time | [Limits and capabilities](limits.md), [Security model](../SECURITY.md) |
| Compatibility | 99.3 % of the Tcl 8.6.16 suite and 98.8 % of the Tcl 9.1.0 suite | [Compatibility](compatibility.md) |

## The same Tcl

Most scripts of tclsh run in ztcl with no change. ztcl runs the test suite of Tcl 8.6.16, and 41,052 of its 41,328 tests that apply pass. It runs the suite of Tcl 9.1.0 too, and 47,737 of its 48,314 tests that apply pass. [Compatibility](compatibility.md) has the count of each file.

On the benchmarks of tclbench, ztcl gives the same result as tclsh in 479 of 516 benchmarks on an Apple M1, and it is 1.56 times as fast as tclsh 9.1.0 there (geometric mean). On a Raspberry Pi 5 the numbers are 474 of 516 and 1.33 times. [Performance](performance.md) has each time.

A `ztcl` program with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` acts as tclsh, with the capabilities of tclsh ([Install](install.md#run-as-tclsh)). [Coming from tclsh](language.md) lists what differs.

## Build a program for each platform

`ztcl build` writes one native binary from a Tcl program. The binary has the scripts and the files of the program in it, and it runs with no install of ztcl. One host builds the binary of each target, with no Zig toolchain: `x86_64-linux`, `aarch64-linux`, `x86_64-macos`, `aarch64-macos`, `x86_64-windows`, and `aarch64-windows`. The same input and target give the same bytes on each build. A hello world with `--strip` is 6.56 MB on x86-64 Linux, with 1.0.0-beta.26.

```console
$ ztcl build --target aarch64-macos -o hello-mac main.tcl
$ ztcl build --target x86_64-windows -o hello.exe main.tcl
```

A project has a project file with its code, its tests, its files, and its capabilities. `ztcl init` makes one, `ztcl run` runs it, `ztcl test` runs its tests, and `ztcl build` makes its binary. `ztcl build --component` writes the program as a WASI component.

Read [Build a program](build.md), [Projects](projects.md), [Targets](targets.md), and [Strip a program](strip.md).

## iOS and Android

`zig build ios` writes the static library of ztcl for iOS devices and for the arm64 and x86-64 simulators, with the C header `ztcl.h`. An app calls the same C API as on a desktop. The build for Android makes the `ztcl` program and `libtcl8.6.so` for arm64 and x86-64, with the JIT, and the tests run in the emulator. The modules `ztcl::location`, `ztcl::motion`, `ztcl::audio`, and `ztcl::device` give a script the sensors and the audio of a phone through the app.

Read [C and iOS](embedding.md#c-and-ios) and [Android](android.md).

## WebAssembly and the browser

The interpreter of the native program is the interpreter of the browser. `ztcl.wasm` runs in a browser and in Node.js, from the npm package `@beetlebug/ztcl`, with the JavaScript module `web/ztcl.mjs`. `ztcl-host.wasm` gives a script Web APIs of the page, such as serial ports, USB, Bluetooth, HID, MIDI, and gamepads, each behind a capability. A script can run in a web page with `dom`, and the [playground](https://beetlebug.org/ztcl/playground/) runs ztcl in the browser.

`ztcl compile --wasm` compiles the procs of a script to a WebAssembly module, and `ztcl::wasm` runs WebAssembly modules and WASI programs inside the limits of a script.

Read [WebAssembly](webassembly.md), [Tcl in a web page](dom.md), [Web APIs](web/README.md), and [`ztcl::wasm`](modules/wasm.md).

## The JIT and code compiled ahead of time

The JIT compiles the bytecode of a proc to machine code (tier 1) and a hot loop (tier 2) on x86-64 Linux and Windows, and on arm64 Linux, macOS, and Android. It is on by default. Recursive `fib(30)` takes 88.9 ms with the JIT and 160 ms with no JIT. `ztcl build --aot` puts the code of tier 1 in the binary at build time, so the program needs no executable memory at run time. The JIT and the interpreter give the same output, the same errors, and the same counts of compute and memory.

Read [The JIT](jit.md) and [Compiled code](build.md#compiled-code).

## The modules

A program of ztcl needs no package from outside for common work. Each module is in the binary:

- Documents: [`ztcl::pdf`](modules/pdf.md) writes PDF files, [`ztcl::typeset`](modules/typeset.md) breaks lines with the algorithm of Knuth and Plass and lays out Markdown into PDF pages, [`ztcl::markdown`](modules/markdown.md) reads CommonMark and GFM, [`ztcl::html`](modules/html.md) parses HTML as a browser does, and [`ztcl::template`](modules/template.md) fills templates in the style of Handlebars.
- Data: [`ztcl::json`](modules/json.md), and [`sqlite3`](modules/sqlite.md) with the Tcl binding of SQLite.
- Networks: [`ztcl::tls`](modules/tls.md) for TLS 1.3, and [`ztcl::websocket`](modules/websocket.md) for a WebSocket client and server.
- Machine learning: [`ztcl::tensor`](modules/tensor.md) has typed tensors with bit-exact results, on the CPU or a GPU, [`ztcl::train`](modules/train.md) trains a small transformer, and [`ztcl::speech`](modules/speech.md) turns speech into text.
- Agents and browsers: [`ztcl::agent`](modules/agent.md) runs an LLM agent loop in an isolated thread, [`ztcl::cdp`](modules/cdp.md) drives a headless Chromium, and [`ztcl::browser`](modules/browser.md) drives web pages in the style of Expect.
- Systems: [`ztcl::vm`](modules/vm.md) starts a Linux guest on the hypervisor of the host, [`ztcl::pty`](modules/pty.md) runs a program on a pseudo-terminal, [`ztcl::watch`](modules/watch.md) gives the changes of files, [`ztcl::vt`](modules/vt.md) keeps the state of a terminal, and [`ztcl::tui`](modules/tui.md) draws widgets in a terminal.

[Modules](modules/README.md) lists each module with its capability and its platforms.

## Go, Rust, and C

The C API of `ztcl.h` is the API of an app: make an interpreter, run a script, read the result, and add commands of the host. The Go binding (`bindings/go/ztcl`) and the Rust crate (`bindings/rust/ztcl`) have the same functions, and the embed SDK of a release has the library, the header, and both bindings. `ztcl sdk install` gets it. Each page of the command reference has its examples in C, Zig, Go, and Rust. For the browser, the JavaScript module of the web build has the same calls.

Read [Programs and SDKs](sdks.md), [C and iOS](embedding.md#c-and-ios), and [Embed in Zig](embedding.md).

## The sandbox

A new interpreter has no file, socket, process, timer, or environment. It has `clock`, which reads the time of the host; an embedder or the `--deny clock` flag turns it off. An embedder or the `--allow` flag turns on each other capability by name, and a script can name its own capabilities in its first lines. `file` and channels stay inside one root folder when the embedder sets one. Each script has limits of compute, memory, nesting, and native stack, so a loop with no end or a large string stops with an error and does not crash the host. With `clock` off and no capability on, a script gives the same output on each run: it depends only on the script, the seed, and the inputs of the embedder.

Threads can run in their own process or in their own microVM, and `ztcl::meter` counts the compute, the memory, and the I/O of each thread.

Read [Security model](../SECURITY.md), [Limits and capabilities](limits.md), [Isolated threads](isolation.md), [Metering](metering.md), and [Sandboxed agents](agents.md).
