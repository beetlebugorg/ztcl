# ztcl

**Modern Tcl for the AI era.** [1.3 to 1.6 times as fast as tclsh 9.1 on tclbench](https://beetlebug.org/ztcl/performance/). Safe by default, and each script ships as one file. ztcl is in beta: the [releases](https://github.com/beetlebugorg/ztcl/releases) page has the newest version.

**Docs:** https://beetlebug.org/ztcl/ · **Playground:** https://beetlebug.org/ztcl/playground/

## What will you make?

- **[Scripts and command-line tools.](https://beetlebug.org/ztcl/usecases/personal-tools/)** Write it, run it, and ship it as one file for Linux, macOS, or Windows, no install needed.
- **[A safe place for other people's code.](https://beetlebug.org/ztcl/usecases/untrusted-code/)** Scripts get no files, network, or programs unless you say so, and they stop at the limits you set.
- **[A scripting language for your app.](https://beetlebug.org/ztcl/usecases/embed/)** Give your users plugins and automation, from Zig, C, or JavaScript.
- **[Numbers and AI.](https://beetlebug.org/ztcl/usecases/ai/)** Tensors are built in: matrix math, all the way to running a small language model.
- **[Coming from tclsh.](https://beetlebug.org/ztcl/tcl91/)** Most Tcl 8.6 scripts run as they are, and Tcl 9.1 is the default.

## How it works

It's a fresh Tcl interpreter written in Zig, with a JIT for the hot paths. Nothing touches your files, network, or programs until you allow it, and every script stops at its compute and memory limits. TLS, HTTP/2, JSON, PDF, and tensors come built in, so your whole program fits in one static file.

> [!WARNING]
> **This project is 100% AI-driven, on purpose.** AI agents write the code, the tests, and the docs. A person sets the direction.
>
> It is an experiment in how far a project can go when you let go of how software "should" be developed and move as fast as the agents permit. An optimization that was too much work before is a 15-minute change now, so we try each one.
>
> The world changed. Tcl looks like a language for people to learn. ztcl is for AI. It is for agents.

## The details

- **Designed with AI in mind.** `ztcl::agent` runs an LLM agent loop in an isolated thread with tools that are Tcl commands. A thread can run in its own microVM. `ztcl debug` serves MCP tools to an agent.
- **Measured with the benchmarks of Tcl.** On tclbench, the benchmark suite of the Tcl core, ztcl gives the result of `tclsh` 9.1.0 in 474 of 516 benchmarks on a Raspberry Pi 5. Over those 474, it is 1.33 times as fast as `tclsh` 9.1.0 and 1.26 times as fast as `tclsh` 8.6.16, at the geometric mean. It is slower on lists, regular expressions, and appends to a string of 1 MB. On an Apple M1, it gives the same result in 479 benchmarks, and over those it is 1.56 times as fast as `tclsh` 9.1.0 and 1.49 times as fast as `tclsh` 8.6.16. [Performance](https://beetlebug.org/ztcl/performance/) has each benchmark and each machine.
- **A microVM for each thread.** `thread::create -isolation vm` runs a Tcl thread in its own Linux guest with no QEMU, on KVM, on Virtualization.framework, or on the Windows Hypervisor Platform. On KVM a guest thread starts in 9.6 ms. `-isolation process` runs a thread in the sandbox of the system. Put code that you do not trust in a VM.
- **WebAssembly in two directions.** `ztcl compile --wasm` makes a module with a WebAssembly function for each proc of a script. `ztcl::wasm` is a wasm engine with its own JIT: it passes the full core spec suite and runs WASI programs of C, Rust, Zig, and TinyGo. A module can drive a native [ztk](https://github.com/beetlebugorg/ztk) window: the [demos](https://github.com/beetlebugorg/ztk-wasm-demos) have a spreadsheet and a vector app in Rust, Go, and JavaScript.
- **A JIT.** Bytecode compiles to machine code for x86-64 and arm64 on Linux, macOS, and Windows.
- **Batteries included.** TLS 1.3, an HTTP/2 server engine, JSON, a typesetter with PDF output, and a terminal emulator, with no C library.
- **Safe by default.** A script has no file, socket, or process access until your program turns on a capability. The compute limit and the memory cap are exact. [Security model](https://beetlebug.org/ztcl/security/).
- **Small.** One static binary. Its one dependency outside the Zig standard library is libghostty-vt, which the build compiles from source into the binary for `ztcl::vt`.
- **Portable.** Linux, macOS, Windows, WebAssembly in the browser, and Node.js.
- **One binary for your program.** `ztcl build` puts the runtime and your scripts in one static binary for each target. One machine can cross-compile the binaries for Linux, macOS, and Windows, on x86-64 and arm64.
- **Made for code from an agent.** The [Learn course](https://beetlebug.org/ztcl/learn/01-read-a-command/) teaches Tcl to review agent code, and the [command reference](https://beetlebug.org/ztcl/reference/) and its `api.json` give an agent each synopsis, error, and capability.

Coming, each in an open issue: the isolation levels `wasm` and `vm-confidential` for threads ([#209](https://github.com/beetlebugorg/ztcl/issues/209)), the rest of the WASI host ([#202](https://github.com/beetlebugorg/ztcl/issues/202)), and https with the HTTP/2 server ([#27](https://github.com/beetlebugorg/ztcl/issues/27)).

## Install

```sh
brew install beetlebugorg/tap/ztcl     # macOS and Linux
npm install @beetlebug/ztcl            # WebAssembly, for the browser and Node.js
```

[Install](https://beetlebug.org/ztcl/install/) has the release binaries and the build from source. [Programs, SDKs, and runtimes](https://beetlebug.org/ztcl/sdks/) tells which form of ztcl you need: the program, an SDK for C, Go, or Rust, a runtime, or the web build.

## Example

<!-- live -->
```tcl
proc fib {n} {
    if {$n < 2} { return $n }
    expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}
}
puts [fib 20]
```

```console
$ ztcl fib.tcl
6765
$ ztcl --compute 1000 fib.tcl
fib.tcl:2: compute limit reached
```

## Documentation

- [The ztcl program](https://beetlebug.org/ztcl/cli/): each subcommand and each flag of the command line
- [Quick start](https://beetlebug.org/ztcl/quickstart/) and [the language](https://beetlebug.org/ztcl/language/)
- [Security model](https://beetlebug.org/ztcl/security/): what a script can reach, the limits, the isolation levels, and the known limits
- [Limits and capabilities](https://beetlebug.org/ztcl/limits/), [threads](https://beetlebug.org/ztcl/threads/), and [the JIT](https://beetlebug.org/ztcl/jit/)
- [Isolated threads](https://beetlebug.org/ztcl/isolation/), [Linux guests](https://beetlebug.org/ztcl/vm/) with `ztcl::vm`, and [sandboxed agents](https://beetlebug.org/ztcl/agents/)
- [Debugging](https://beetlebug.org/ztcl/debugging/): probes, record and replay, limit errors, slow procs, and MCP tools
- [Tcl 9.1 and Tcl 8.6](https://beetlebug.org/ztcl/tcl91/) and [TLS 1.3](https://beetlebug.org/ztcl/tls/)
- [Build a program](https://beetlebug.org/ztcl/build/): one native binary for Linux, macOS, or Windows, from any host, with `ztcl build`
- [Strip a program](https://beetlebug.org/ztcl/strip/): a runtime with only the commands, capabilities, and modules that the scripts use, with `ztcl build --strip`
- [Embed in Zig](https://beetlebug.org/ztcl/embedding/) and [WebAssembly](https://beetlebug.org/ztcl/webassembly/)
- [libztcl](https://beetlebug.org/ztcl/libztcl/): build C programs and Tcl extensions against ztcl, as libtcl8.6
- [Performance](https://beetlebug.org/ztcl/performance/) and the [FAQ](https://beetlebug.org/ztcl/faq/)
- For contributors: [docs/dev/](docs/dev/README.md) has the plans, the task lists, and the test results.

## Status

ztcl is experimental, and its APIs can change in any release. It passes 40,230 of the 40,497 tests of the Tcl 8.6.16 suite that apply to it (99.3 %), and 37,514 of the 39,586 tests of the Tcl 9.1.0 suite that apply to it (94.8 %), so it is not yet a drop-in replacement for Tcl. [Compatibility](https://beetlebug.org/ztcl/compatibility/) has the open tests by area and by file. AI coding agents wrote the code and the docs, under human direction. Review the code before you depend on it. The [issues](https://github.com/beetlebugorg/ztcl/issues) and the [milestones](https://github.com/beetlebugorg/ztcl/milestones) have the roadmap.

## Contributing

A contribution starts in a [Discussion](https://github.com/beetlebugorg/ztcl/discussions): a bug with the smallest script that shows it, or an idea with the use that you have for it. A maintainer makes an issue from the Discussion, and an AI agent of the project does the work of the issue. Do not open an issue or a pull request yourself. [CONTRIBUTING.md](https://beetlebug.org/ztcl/contributing/) has the steps, and [DISCUSSIONS.md](https://github.com/beetlebugorg/ztcl/blob/main/DISCUSSIONS.md) has what a discussion of a bug, an idea, or a question must give.

## Contact

Write to [opensource@beetlebug.org](mailto:opensource@beetlebug.org) about ztcl. Start a [Discussion](https://github.com/beetlebugorg/ztcl/discussions) for a bug or a request, and report a security problem as [SECURITY.md](https://beetlebug.org/ztcl/security/) says.

## License

The code is BSD-2-Clause: see [LICENSE](LICENSE). The code examples of the documentation are BSD-2-Clause too.

The documentation, the book, and the website are [CC BY-NC-SA 4.0](LICENSE-docs): share and adapt them with credit, under the same license, and not for commercial use.

[References](https://beetlebug.org/ztcl/references/tcl/) credits Tcl and the other sources.
