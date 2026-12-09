# Programs, SDKs, and runtimes

ztcl comes in several forms: a program, SDKs for other languages, runtimes, and a web build. This page tells which one you need and how to get it. [ztk](https://beetlebug.org/ztk/sdks/) has the same page for the GUI toolkit.

## Which one do I need?

| I want to | I need | Get it with |
|---|---|---|
| Run Tcl scripts | the `ztcl` program | `brew install beetlebugorg/tap/ztcl`, or the release archive ([Install](install.md)) |
| Ship a script as one program file | the `ztcl` program, which has the runtime of its own platform | `ztcl build` ([Build a program](build.md)) |
| Run Tcl in a browser or in Node.js | the web build | `npm install @beetlebug/ztcl` ([WebAssembly](webassembly.md)) |
| Embed ztcl in a Zig program | the Zig package | `zig fetch --save git+https://github.com/beetlebugorg/ztcl` ([Embed in Zig](embedding.md)) |
| Embed ztcl in a C, Go, or Rust program | the embed SDK and a binding | `zig build embed` for now (see [Gaps](#gaps)) ([C and iOS](embedding.md#c-and-ios)) |
| Run a C program or a Tcl extension written for Tcl 8.6 | the libztcl SDK | the release archive `libztcl-VERSION-TARGET.tar.gz` ([libztcl](libztcl.md)) |
| Use speech to text from C, Go, or Rust | the speech SDK | `zig build libspeech` for now (see [Gaps](#gaps)) ([`ztcl::speech`](modules/speech.md)) |
| Write a window app | ztk, not ztcl | [ztk: programs, SDKs, and runtimes](https://beetlebug.org/ztk/sdks/) |

## The words

- A **program** is a file that you run: `ztcl`, or `ztk` for the toolkit.
- An **SDK** is a set of files that you link into a program of your own in another language: a library, its headers, and a pkg-config file.
- A **binding** is the code of one language over an SDK: the Go package `bindings/go/ztcl` and the Rust crate `bindings/rust/ztcl`.
- A **runtime** is a prebuilt program that `ztcl build` copies and puts your scripts into.
- The **web build** is the WebAssembly files and the JavaScript module for a browser and Node.js.

## The ztcl program

The program runs a script, opens the shell, and has the tools of ztcl: `ztcl build`, `ztcl test`, `ztcl debug`, `ztcl code`, and the others of [The ztcl program](cli.md). Each release has one archive for each platform:

| File | Platform |
|---|---|
| `ztcl-VERSION-x86_64-linux-musl.tar.gz`, `ztcl-VERSION-aarch64-linux-musl.tar.gz` | Linux, with no dependency on the C library of the system |
| `ztcl-VERSION-x86_64-macos.tar.gz`, `ztcl-VERSION-aarch64-macos.tar.gz` | macOS |
| `ztcl-VERSION-x86_64-windows.zip` | Windows |

An archive has the program, `ztcl-aot.wasm` (the compiler of `ztcl build --aot`), the licenses, and a README. Homebrew and the Arch Linux package install the same program. With the name `tclsh`, the program acts as tclsh ([Install](install.md#run-as-tclsh)).

## Runtimes

`ztcl build` makes one program file from your scripts. It copies a runtime and adds the scripts to the copy. The `ztcl` program is the runtime of its own platform, so a build for the computer that you work on needs nothing more. A build for another platform needs the runtime of that platform: [Build a program](build.md) tells where `ztcl build` looks for it.

## The web build

The package [`@beetlebug/ztcl`](https://www.npmjs.com/package/@beetlebug/ztcl) has the WebAssembly files, the JavaScript module, the worker, and the TypeScript types. The release has the same files in `ztcl-VERSION-wasm.tar.gz`.

| File | What it is |
|---|---|
| `ztcl.wasm` | The interpreter, with no capability. |
| `ztcl-host.wasm` | The interpreter with the `web::` commands of the browser ([Web APIs](web/README.md)). |
| `ztcl-shell.wasm` | The interpreter with the shell of the site. |
| `web/ztcl.mjs` | The JavaScript module that loads a WebAssembly file and runs scripts. |

[WebAssembly](webassembly.md) has the API.

## The Zig package

A Zig program adds ztcl as a package and builds it from source with its own `zig build`. It needs no SDK. [Embed in Zig](embedding.md) has the steps and the API.

## The embed SDK

The embed SDK is the C API of `include/ztcl.h` in the static library `libztcl-embed.a`. A C, Go, or Rust program links it. The interpreter has no capability by default, so a script cannot reach the files, the network, or the processes of the computer.

- C: include `ztcl.h` and link `libztcl-embed.a`.
- Go: the package `github.com/beetlebugorg/ztcl/bindings/go/ztcl`.
- Rust: the crate `bindings/rust/ztcl`.

[C and iOS](embedding.md#c-and-ios) has the API and examples in each language. Each page of the command reference has its examples in C, Zig, Go, and Rust, made from this API (ztcl#2047).

## The libztcl SDK

libztcl is ztcl in the form of the library of Tcl 8.6: `libtcl8.6`, its stub library, the headers of Tcl 8.6.16, `tclConfig.sh`, and `tcl.pc`. A program or an extension written for the C API of Tcl links it with no change. Use it for an old C program. For a new program, use the embed SDK.

The release has `libztcl-VERSION-TARGET.tar.gz` for Linux (x86-64, glibc) and macOS (arm64 and x86-64). [libztcl](libztcl.md) has the files of the SDK and the steps.

## The speech SDK

`libztcl-speech` is the C ABI of [`ztcl::speech`](modules/speech.md), with its Go and Rust bindings in `bindings/go/speech` and `bindings/rust/speech`.

## Gaps

You can get these SDKs only with a build from source today. A release file and a `ztcl sdk install` command, as `ztk sdk install` has, come next:

| SDK | Build command |
|---|---|
| The embed SDK | `zig build embed` |
| The speech SDK | `zig build libspeech` |
| The runtimes of other platforms | `zig build runtimes` |
| libztcl for Windows and for arm64 Linux | none yet (ztcl#1626 for Windows) |
