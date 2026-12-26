# Programs, SDKs, and runtimes

ztcl comes in several forms: a program, SDKs for other languages, runtimes, and a web build. This page tells which one you need and how to get it. [ztk](https://beetlebug.org/ztk/sdks/) has the same page for the GUI toolkit.

## Which one do I need?

| I want to | I need | Get it with |
|---|---|---|
| Run Tcl scripts | the `ztcl` program | `brew install beetlebugorg/tap/ztcl`, or the release archive ([Install](install.md)) |
| Ship a script as one program file | the `ztcl` program, which has the runtime of its own platform | `ztcl build` ([Build a program](build.md)) |
| Ship a script for another platform | the runtime of that platform | `ztcl runtime install TARGET`, or `ztcl build --target T` asks ([Runtimes](#runtimes)) |
| Run Tcl in a browser or in Node.js | the web build | `npm install @beetlebug/ztcl` ([WebAssembly](webassembly.md)) |
| Embed ztcl in a Zig program | the Zig package | `zig fetch --save git+https://github.com/beetlebugorg/ztcl` ([Embed in Zig](embedding.md)) |
| Embed ztcl in a C, Go, or Rust program | the embed SDK and a binding | `ztcl sdk install`, then `eval "$(ztcl sdk env)"` ([The embed SDK](#the-embed-sdk)) |
| Run a C program or a Tcl extension written for Tcl 9.1 or Tcl 8.6 | the libztcl SDK | the release archive `libztcl-VERSION-TARGET.tar.gz` for Tcl 9.1, or `libztcl8.6-VERSION-TARGET.tar.gz` for Tcl 8.6 ([libztcl](libztcl.md)) |
| Use speech to text from C, Go, or Rust | the speech SDK | `ztcl sdk install speech`, then `eval "$(ztcl sdk env speech)"` ([The speech SDK](#the-speech-sdk)) |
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
| `ztcl-VERSION-x86_64-linux-musl.symbols.tar.gz`, `ztcl-VERSION-aarch64-linux-musl.symbols.tar.gz` | The debug data of the Linux programs, to read a crash report ([A crash of ztcl](debugging.md#a-crash-of-ztcl)). You do not need it to run ztcl. |

An archive has the program, `ztcl-aot.wasm` (the compiler of `ztcl build --aot`), the licenses, and a README. Homebrew and the Arch Linux package install the same program. With the name `tclsh`, the program acts as tclsh ([Install](install.md#run-as-tclsh)).

## Runtimes

`ztcl build` makes one program file from your scripts. It copies a runtime and adds the scripts to the copy. The `ztcl` program is the runtime of its own platform, so a build for the computer that you work on needs nothing more. For another platform, `ztcl runtime install TARGET` downloads the runtime, checks it, and keeps it in the cache of your user. `ztcl build --target T` asks before it downloads a missing runtime, and downloads with no question with `--yes` or `ZTCL_RUNTIME_DOWNLOAD=1`.

The release has `ztcl-runtime-VERSION-TARGET.gz` for each target and each SDK. `ztcl-runtime-VERSION-docs.gz` is the doc pack, the pages of [`ztcl doc`](#the-pages-of-ztcl-doc). `ztcl-runtimes-VERSION.json` lists them with their size and SHA-256, and `ztcl-runtimes-VERSION.json.sig` is its Ed25519 signature. `ztcl runtime` installs a file only when the signature checks with the key in the program, the list is for the same version as the program, and the SHA-256 is the one in the list. [Build a program](build.md) tells where `ztcl build` looks for a runtime.

| Command | Description |
|---|---|
| `ztcl runtime list` | Each target, and where its runtime is. |
| `ztcl runtime install TARGET...` | Downloads, checks, and installs runtimes. `all` names each target. |
| `ztcl runtime update` | Gets the runtimes of this version in place of those of an older version. |
| `ztcl runtime remove TARGET...`, `ztcl runtime prune` | Removes runtimes, or those of the other versions, from the cache. |
| `ztcl runtime path TARGET` | The file of the runtime of TARGET. |

## The web build

The package [`@beetlebug/ztcl`](https://www.npmjs.com/package/@beetlebug/ztcl) has the WebAssembly files, the JavaScript module, the worker, and the TypeScript types. The release has the same files in `ztcl-VERSION-wasm.tar.gz`.

| File | What it is |
|---|---|
| `ztcl.wasm` | The interpreter, with no capability. |
| `ztcl-host.wasm` | The interpreter with the `web::` commands of the browser ([Web APIs](web/README.md)). |
| `ztcl-shell.wasm` | The interpreter with the shell of the site. |
| `web/ztcl.mjs` | The JavaScript module that loads a WebAssembly file and runs scripts. |

[WebAssembly](webassembly.md) has the API.

## The pages of ztcl doc

`ztcl doc NAME` prints the page of a command, a subcommand, or a module in the terminal: the description, the options, the examples, and the errors.

```console
$ ztcl doc lsort
$ ztcl doc string range
$ ztcl doc ztcl::json
$ ztcl doc -all
```

The pages are not in the program. They are in the doc pack, one download of about 1.2 MB with the same signature and checks as a runtime. `ztcl runtime install docs` downloads it, and so does `ztcl doc` with `--yes` or `ZTCL_RUNTIME_DOWNLOAD=1`. Without the pack, `ztcl doc` prints the synopsis and the options, which are in the program, and stderr names the command that gets the pages. For a name with no such text, such as a module, it asks on the terminal for the download. A script gets no question and makes no request. `--offline` asks no question and makes no request.

With the pack in the cache, `ztcl doc` needs no network. For a computer with no network, run `ztcl runtime install docs` on another computer with the same version of ztcl, and copy the folder of the file that it prints to the folder that `ztcl doc --offline` names. A package of a system can have the folder as `lib/ztcl/runtime/docs/` next to `bin/`.

## The Zig package

A Zig program adds ztcl as a package and builds it from source with its own `zig build`. It needs no SDK. [Embed in Zig](embedding.md) has the steps and the API.

## The embed SDK

The embed SDK is the C API of `include/ztcl.h` in the static library `libztcl-embed.a`. A C, Go, or Rust program links it. The interpreter has no capability by default, so a script cannot reach the files, the network, or the processes of the computer.

1. Get the SDK: `ztcl sdk install`. It downloads one archive for your platform, checks it, and keeps it in the cache of your user.
2. Give the SDK to your tools in each new shell: `eval "$(ztcl sdk env)"`. In PowerShell, use `ztcl sdk env -shell pwsh | Invoke-Expression`. It sets `ZTCL_SDK`, `ZTCL_LIB_DIR`, `CGO_LDFLAGS`, `PKG_CONFIG_PATH`, and `RUSTFLAGS`.
3. Build with `cc`, `go build`, or `cargo build` as usual.

- C: `cc app.c $(pkg-config --cflags --libs ztcl)`.
- Go: the package `github.com/beetlebugorg/ztcl/bindings/go/ztcl`, also in `go/` of the SDK.
- Rust: the crate in `rust/` of the SDK. Its `build.rs` finds the library through `ZTCL_LIB_DIR`.

`libztcl-embed.a` for Linux has its debug data, so a debugger shows the lines of ztcl in your program: the file has about 119 MB on x86-64. `strip` removes the data from the program that links it. `ztcl sdk path` gives the folder of the SDK. [C and iOS](embedding.md#c-and-ios) has the API and examples in each language. Each page of the command reference has its examples in C, Zig, Go, and Rust, made from this API (ztcl#2047).

## The libztcl SDK

libztcl is ztcl in the form of the library of Tcl: the library, its stub library, the headers, `tclConfig.sh`, and `tcl.pc`. A program or an extension written for the C API of Tcl links it with no change. Use it for an old C program. For a new program, use the embed SDK.

The release has `libztcl-VERSION-TARGET.tar.gz`, the library of Tcl 9.1, and `libztcl8.6-VERSION-TARGET.tar.gz`, the library of Tcl 8.6 with the headers of Tcl 8.6.16, for Linux (x86-64, glibc) and macOS (arm64 and x86-64). [libztcl](libztcl.md) has the files of the SDK and the steps.

The Linux library has no debug data. `libztcl-VERSION-TARGET.symbols.tar.gz`, or `libztcl8.6-VERSION-TARGET.symbols.tar.gz`, has it in the file `libtcl9.1.so.debug` or `libtcl8.6.so.debug`. Put that file next to the library, and `gdb` shows the functions and the lines of ztcl.

## The speech SDK

`libztcl-speech` is the C ABI of [`ztcl::speech`](modules/speech.md) in a shared library, with its Go and Rust bindings in `bindings/go/speech` and `bindings/rust/speech`. The release has it for Linux (x86-64 and arm64, glibc), macOS (arm64 and x86-64), and x86-64 Windows.

1. Get the SDK: `ztcl sdk install speech`. It downloads one archive for your platform, checks it, and keeps it in the cache of your user.
2. Give the SDK to your tools in each new shell: `eval "$(ztcl sdk env speech)"`, or `ztcl sdk env speech -shell pwsh | Invoke-Expression` in PowerShell. It sets the same variables as the embed SDK, for the folder of the speech SDK.
3. Build with `cc`, `go build`, or `cargo build` as usual.

- C: `cc app.c $(pkg-config --cflags --libs ztcl-speech)`, with `#include <ztcl/speech.h>`.
- Go: the package `speech` in `go/speech` of the SDK.
- Rust: the crate in `rust/` of the SDK. Its `build.rs` finds the library through `ZTCL_LIB_DIR`.

The SDK has `lib/` (`bin/` for the DLL on Windows), `include/ztcl/speech.h`, `ztcl-speech.pc`, `go/`, `rust/`, and the license files. `ztcl sdk path speech` gives its folder.

## Gaps

You can get these only with a build from source today:

| SDK | Build command |
|---|---|
| libztcl for Windows and for arm64 Linux | none yet (ztcl#1626 for Windows) |
