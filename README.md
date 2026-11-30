# ztcl

Scripts you can trust. Write scripts and command-line tools that ship as one file, run code that other people wrote with a hard limit on what it can touch, and add a scripting language to your own program, all in Tcl. ztcl is in beta: the [releases](https://github.com/beetlebugorg/ztcl/releases) page has the newest version.

**Docs:** https://beetlebug.org/ztcl/ · **Playground:** https://beetlebug.org/ztcl/playground/

## What do you want to do?

- **Write a script or a command-line tool.** `ztcl init hello`, `ztcl run`, then `ztcl build -o hello --embed lib main.tcl` makes one program file that runs with no Tcl installed. [Write your first tool](https://beetlebug.org/ztcl/usecases/personal-tools/)
- **Run other people's code safely.** `ztcl untrusted.tcl` gives the script no files, network, programs, or clock; `--compute N` and `--mem BYTES` stop it at your limits; `--allow file --root ./data` gives it one folder. [Run untrusted code](https://beetlebug.org/ztcl/usecases/untrusted-code/)
- **Add a scripting language to your program.** Zig: `zig fetch --save git+https://github.com/beetlebugorg/ztcl`. C and C++: `libztcl`, with the C API of Tcl 8.6. JavaScript: `npm install @beetlebug/ztcl`. [Embed it](https://beetlebug.org/ztcl/usecases/embed/)
- **Work with numbers and AI models.** `package require ztcl::tensor` gives tensors for matrix math, enough to run a small language model. [Numeric and AI work](https://beetlebug.org/ztcl/usecases/ai/)
- **Move from tclsh.** `ztcl --tcl 8.6 script.tcl` runs a Tcl 8.6 script: 38,801 of the 47,133 tests of the Tcl 8.6.16 suite pass. [Tcl 9.1 and 8.6](https://beetlebug.org/ztcl/tcl91/)

## How it works

ztcl is a Tcl interpreter in Zig. It runs Tcl 9.1 scripts, and Tcl 8.6 scripts with `--tcl 8.6`, with a JIT that is on by default. Each command that reaches the computer exists only when you allow it, and each script stops at its compute and memory limits. The standard library has TLS, HTTP/2, JSON, PDF, and tensors, with no C library.

> [!IMPORTANT]
> **This project is 100% AI-driven, on purpose.** AI agents write the code, the tests, and the docs. A person sets the direction.
>
> It is an experiment in how far a project can go when you let go of how software "should" be developed and move as fast as the agents permit. An optimization that was too much work before is a 15-minute change now, so we try each one.
>
> The world changed. Tcl looks like a language for people to learn. ztcl is for AI. It is for agents.

## The details

- **Designed with AI in mind.** `ztcl::agent` runs an LLM agent loop in an isolated thread with tools that are Tcl commands. A thread can run in its own microVM. `ztcl debug` serves MCP tools to an agent.
- **Measured on real tasks.** On 9 real-world tasks, ztcl is faster than `tclsh` 8.6.16 on each task, and 1.8 times as fast at the median. It is faster than Python 3.14 on 6 of 11 tasks, and slower on base64, CSV, a regex over a web log, and word frequency. On TLS, the two spreads overlap. Go is faster on 7 of 11, and Zig on all 11. [bench/compare](bench/compare/README.md) has the programs, and [Performance](https://beetlebug.org/ztcl/performance/) has the charts. A 50 times speedup over `tclsh` holds only for a narrow micro benchmark: an integer loop in one proc.
- **A microVM for each thread.** `thread::create -isolation vm` runs a Tcl thread in its own Linux guest with no QEMU, on KVM, on Virtualization.framework, or on the Windows Hypervisor Platform. On KVM a guest thread starts in 9.6 ms. `-isolation process` runs a thread in the sandbox of the system. Put code that you do not trust in a VM.
- **WebAssembly in two directions.** `ztcl compile --wasm` makes a module with a WebAssembly function for each proc of a script. `ztcl::wasm` is a wasm engine with its own JIT: it passes the full core spec suite and runs WASI programs of C, Rust, Zig, and TinyGo. A module can drive a native [ztk](https://github.com/beetlebugorg/ztk) window: the [demos](https://github.com/beetlebugorg/ztk-wasm-demos) have a spreadsheet and a vector app in Rust, Go, and JavaScript.
- **A JIT.** Bytecode compiles to machine code for x86-64 and arm64 on Linux, macOS, and Windows.
- **Batteries included.** TLS 1.3, an HTTP/2 server engine, JSON, a typesetter with PDF output, and a terminal emulator, with no C library.
- **Safe by default.** A script has no file, socket, or process access until your program turns on a capability. The compute limit and the memory cap are exact. [Security model](https://beetlebug.org/ztcl/security/).
- **Small.** One static binary. Its one dependency outside the Zig standard library is libghostty-vt, which the build compiles from source into the binary for `ztcl::vt`.
- **Portable.** Linux, macOS, Windows, WebAssembly in the browser, and Node.js.
- **One binary for your program.** `ztcl build` puts the runtime and your scripts in one static binary for Linux, macOS, or Windows.
- **Made for code from an agent.** The [Learn course](https://beetlebug.org/ztcl/learn/01-read-a-command/) teaches Tcl to review agent code, and the [command reference](https://beetlebug.org/ztcl/reference/) and its `api.json` give an agent each synopsis, error, and capability.

Coming, each in an open issue: the isolation levels `wasm` and `vm-confidential` for threads ([#209](https://github.com/beetlebugorg/ztcl/issues/209)), the rest of the WASI host ([#202](https://github.com/beetlebugorg/ztcl/issues/202)), and https with the HTTP/2 server ([#27](https://github.com/beetlebugorg/ztcl/issues/27)).

## Install

```sh
brew install beetlebugorg/tap/ztcl     # macOS and Linux
npm install @beetlebug/ztcl            # WebAssembly, for the browser and Node.js
```

[Install](https://beetlebug.org/ztcl/install/) has the release binaries and the build from source.

## Example

<!-- live -->
```tcl
proc fib {n} {
    if {$n < 2} { return $n }
    expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}
}
puts [fib 20]
```

```sh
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

ztcl is experimental, and its APIs can change in any release. It passes 38,054 of the 47,133 tests of the Tcl 8.6.16 suite, so it is not yet a drop-in replacement for Tcl. AI coding agents wrote the code and the docs, under human direction. Review the code before you depend on it. The [issues](https://github.com/beetlebugorg/ztcl/issues) and the [milestones](https://github.com/beetlebugorg/ztcl/milestones) have the roadmap.

## Contributing

A contribution starts in a [Discussion](https://github.com/beetlebugorg/ztcl/discussions): a bug with the smallest script that shows it, or an idea with the use that you have for it. A maintainer makes an issue from the Discussion, and an AI agent of the project does the work of the issue. Do not open an issue or a pull request yourself. [CONTRIBUTING.md](https://beetlebug.org/ztcl/contributing/) has the steps, and [DISCUSSIONS.md](https://github.com/beetlebugorg/ztcl/blob/main/DISCUSSIONS.md) has what a discussion of a bug, an idea, or a question must give.

## Contact

Write to [opensource@beetlebug.org](mailto:opensource@beetlebug.org) about ztcl. Start a [Discussion](https://github.com/beetlebugorg/ztcl/discussions) for a bug or a request, and report a security problem as [SECURITY.md](https://beetlebug.org/ztcl/security/) says.

## License

BSD-2-Clause. See [LICENSE](LICENSE). [References](https://beetlebug.org/ztcl/references/tcl/) credits Tcl and the other sources.
