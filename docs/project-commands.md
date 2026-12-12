# Commands in Rust and Go

A project can have commands of Tcl that are written in Rust or Go. Put a crate or a Go module in a folder of the project. `ztcl run` and `ztcl build` compile it to WebAssembly with cargo or go, put the module in the program, and load it before `main`. A command of a crate is a command of Tcl in the namespace `::rust`, and a command of Go is in `::go`.

The module runs in the wasm engine of ztcl, as a C package of [`ztcl::wasm package`](modules/wasm.md) does. One module works on each target, so `ztcl build --target T` needs no toolchain for T.

## A first command

You need Rust and its target of WASI:

```sh
rustup target add wasm32-wasip1
```

A project with one crate in the folder `rust`:

```
polyglot/
  ztcl.project
  main.tcl
  rust/
    Cargo.toml
    src/lib.rs
```

`rust/Cargo.toml` makes a library of the type `cdylib` and names the SDK of ztcl, the crate `ztcl-ext`. Its library is `ztcl`:

```toml
[package]
name = "polyglot"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib"]

[dependencies]
ztcl = { package = "ztcl-ext", git = "https://github.com/beetlebugorg/ztcl" }
```

A command is a function `fn(args: &[&str]) -> R`. `args` are the words after the name of the command. `R` is `String`, `&str`, `()`, or `Result<T, E>`, where `T` and `E` have `to_string`. An `Err` is an error of Tcl with its text. `ztcl::commands!` names the commands of the crate, one time, at the end of `src/lib.rs`:

```rust
fn greet(args: &[&str]) -> Result<String, String> {
    match args {
        [name] => Ok(format!("hello {name}")),
        _ => Err("wrong # args: should be \"greet name\"".into()),
    }
}

fn add(args: &[&str]) -> Result<i64, String> {
    args.iter()
        .map(|a| a.parse::<i64>().map_err(|_| format!("expected integer but got \"{a}\"")))
        .sum()
}

ztcl::commands!(greet, add);
```

`main.tcl` calls them:

```tcl
puts [rust::greet World]
puts [rust::add 1 2 3]
```

```sh
ztcl run          # hello World, then 6
ztcl build        # build/polyglot, with the module in it
```

The folder `examples/extensions/` of the repository has this project.

## Call Tcl from Rust

`ztcl::eval` runs a script in the interpreter of the command and gives its result, or the error as `Err`:

```rust
fn twice(args: &[&str]) -> Result<String, String> {
    ztcl::eval(&format!("string repeat {{{}}} 2", args.join(" ")))
}
```

`ztcl::register(name, f)` makes a command from a closure, for a name that the crate knows only when it runs.

## A command in Go

You need Go 1.24 or later. A Go extension is a module with the package `main` that imports the SDK, `github.com/beetlebugorg/ztcl/sdk/go`:

```sh
cd go
go mod init example.com/polyglot
go get github.com/beetlebugorg/ztcl/sdk/go@main
```

A command is a `ztcl.Func`, a `func(args []string) (string, error)`. `ztcl.Command` registers it in a `func init`. `func main` stays empty: go needs it, and the module never runs it.

```go
package main

import (
	"strings"

	"github.com/beetlebugorg/ztcl/sdk/go"
)

func Greet(args []string) (string, error) {
	return "hello " + strings.Join(args, " "), nil
}

func init() {
	ztcl.Command("greet", Greet)
}

func main() {}
```

```tcl
puts [go::greet World]
```

`ztcl.Eval` runs a script in the interpreter and gives its result, or the error. A panic in a command is an error of Tcl. The build runs `go build -buildmode=c-shared` with `GOOS=wasip1` and `GOARCH=wasm`.

## The key extensions

With no key `extensions`, each folder of the project with a `Cargo.toml` or a `go.mod` (the folder of the project and the folders right under it, not `build`, `target`, or a hidden folder) is an extension with the default values. The key gives the list:

```tcl
extensions {
    {path rust}
    {path fast namespace {} names {fast_sum fsum}}
    {path util helper 1}
}
```

| Key | Description |
|---|---|
| `path` | The folder of the crate. |
| `lang` | `rust` or `go`. The default comes from the folder: a `go.mod` gives `go`. |
| `mode` | `wasm`, the default, or `native` for Rust linked into the program ([The mode native](#the-mode-native)). |
| `namespace` | The namespace of the commands: `::rust` by default, `::go` for Go. `{}` puts them in the global namespace. |
| `names` | Pairs of the name in the crate and the name in Tcl. |
| `helper` | `1` for a crate that may register no command. |

## What a module can do

A module runs in the sandbox of the program. Its standard output and error go to the ones of the program. It has no sockets of the host. With the capability `file`, it has the current folder of the program as its folder `/`: a relative path of `std::fs` or `os.ReadFile`, such as `data/in.txt`, is a path in that folder, and the root folder of the program (`--root`) bounds it as it bounds `open`. With no capability `file`, it has no folder, and a call of `std::fs` or `os` fails. With no capability `clock`, its clock is steady: it starts at 0 and steps 1 µs at each read, so a run stays deterministic. The limits of the interpreter apply to the scripts that it runs with `ztcl::eval`.

## The mode native

With `mode native`, `ztcl build` links the crate into the program in place of a module of wasm. A command in the program costs a call of a function, with no copy of the words into the memory of a module, and the crate can use each crate and system call of its target.

```tcl
format 1
kind   app
name   fast
main   main.tcl
allow  {native}
extensions {{path rust mode native}}
```

The code of a native crate runs in the process with no sandbox and no limit, as a program does: it can read files, open sockets, and stop the process. For this reason the project must have `native` in `allow`. `native` is a grant of the build, not a capability of the program: the scripts get no capability from it.

A native crate is a library of the type rlib, the default type of a crate with `src/lib.rs`. For a crate of both modes, give both types: `crate-type = ["cdylib", "rlib"]`. The build writes a crate in `build/ext/native` that depends on each native crate, and cargo links it with `libztcl-runtime.a`, the runtime of ztcl as a library, into one static program. It needs the Rust target of the program:

| Target | Rust target |
|---|---|
| `x86_64-linux` | `x86_64-unknown-linux-musl` |
| `aarch64-linux` | `aarch64-unknown-linux-musl` |
| `x86_64-macos` | `x86_64-apple-darwin` |
| `aarch64-macos` | `aarch64-apple-darwin` |

The build takes `libztcl-runtime.a` from `ZTCL_RUNTIME_LIB`, then from `../lib/ztcl/runtime/TARGET/` next to the `ztcl` program, then from the runtime `native-TARGET` of the cache of `ztcl runtime`. A missing one comes from the release of this version of ztcl, as the runtimes of `ztcl build --target` do: the build asks first, or downloads it with no question with `--yes` or `ZTCL_RUNTIME_DOWNLOAD=1`, and checks the signature of the release and the SHA-256 of the file. `ztcl runtime install native-x86_64-linux` gets it in advance. In a checkout of ztcl, `zig build runtime-lib -Dapp-target=TARGET` makes it in `zig-out/lib`. A panic in a command of the mode native is an error of Tcl: `the command panicked: MESSAGE`. `ztcl run` does not link a program: build it with `ztcl build`, then run `build/NAME`. Go has only the mode wasm in this version.

## The cache

`ztcl run` and `ztcl build` keep each module in `build/ext/cache`, under the SHA-256 of `Cargo.toml`, `Cargo.lock`, and the sources of `src`, or of `go.mod`, `go.sum`, and the `.go` files. A run with no change runs no cargo and no go. A change in a dependency outside the folder, such as a `path` of `Cargo.toml` or a `replace` of `go.mod`, is not in the key: remove `build/ext/cache` to build again.

## The findings

Before cargo runs, the build checks each crate. A crate that cannot give a command stops the build with a finding: what the build found, the file and the line, a hint, the smallest fix to copy, the line of Tcl that calls the command, and a link to this page. `ztcl build -json` writes each finding as one line of JSON with the keys `code`, `level`, `file`, `line`, `message`, `hint`, `fix`, `call`, and `docs`, for an editor or an agent.

```
ztcl build: error[no-commands] rust/src/lib.rs:1: the crate registers no command: fn greet(args: &[&str]) at line 1, and no ztcl::commands! call
  hint: name each command in ztcl::commands! at the end of src/lib.rs; a command is fn(&[&str]) -> String or Result<String, String>
  fix:
    ztcl::commands!(greet, add);
  then in Tcl: rust::greet World
  docs: https://beetlebug.org/ztcl/project-commands/#no-commands  example: examples/extensions/
```

Rust and Go share the codes where the case is the same.

### bin-crate

The crate is a program, with `fn main` in `src/main.rs`, or has no `crate-type = ["cdylib"]`. Add the section `[lib]` to `Cargo.toml` and put the commands in `src/lib.rs`.

### no-sdk

`Cargo.toml` names no SDK, or `go.mod` has no requirement of it. Add the line of `ztcl-ext` to `[dependencies]`, or run `go get github.com/beetlebugorg/ztcl/sdk/go@main`.

### no-module

The Go extension has no `go.mod`.

### no-import

A Go package does not import the SDK, such as a program with code in `func main`. The fix registers its functions of the signature of a command in a `func init`.

### not-main

A Go package of commands is the package `main`.

### no-main

The package `main` has no `func main`, which go needs. Add an empty one.

### no-commands

The crate has no `ztcl::commands!` and no `ztcl::register`, the Go package has no `ztcl.Command`, or the module registers no command when it loads. The fix names the functions of the crate that have the signature of a command. A crate that only helps another one gets `helper 1` in the key `extensions`.

### not-listed

A warning: a function has the signature of a command, and `ztcl::commands!` or `ztcl.Command` does not name it.

### two-lists

The crate calls `ztcl::commands!` more than one time. Each call defines the same exports, so cargo stops. Put each command in one call.

### signature

A function of `ztcl::commands!` has another signature than `fn(args: &[&str]) -> R`, or a function of `ztcl.Command` is no `func(args []string) (string, error)`. The finding names the function, or gives the error of go.

### clash

A command has the name of a command that the namespace has already, such as `list` in the global namespace. Give it another name with `names`, or keep the default namespace.

### not-yet

The entry asks for the mode `native` for Go, which this version does not build. Use the mode `wasm`.

### native-not-allowed

An entry of the mode `native`, and `ztcl.project` has no `native` in `allow`. Add `allow {native}`, or use the mode `wasm`.

### native-run

`ztcl run` does not link a program for the mode `native`. Run `ztcl build`, then `build/NAME`.

### native-target

The mode `native` has no runtime for the target of the build. It builds for Linux and macOS.

### no-runtime-lib

The build found no `libztcl-runtime.a` for the target, and did not download it. Run `ztcl runtime install native-TARGET`, give `ztcl build --yes`, or set `ZTCL_RUNTIME_LIB` to the file.

### no-rlib

A crate of the mode `native` has a `crate-type` with no `rlib`, or has no `src/lib.rs`. Add `rlib` to its types.

### no-cargo

The build cannot run `cargo`. Install Rust from rustup.rs.

### no-go

The build cannot run `go`. Install Go 1.24 or later.

### no-target

Rust has no standard library for `wasm32-wasip1`, or for the target of the mode native. Run `rustup target add` with the target that the finding names.

### compile

cargo or go stopped with an error. The finding has the end of its output.

### load

The module does not load in the wasm engine of ztcl.

## For a bundler

The module `ztcl` of the package of ztcl has the build, so a program such as `ztk bundle` needs no `ztcl` program: `extensions.plan` gives the extensions of a project, and `extensions.build` gives the entries of the payload and the findings. The entries are the modules, `ext/NAME.wasm`, and the script `ext/load.tcl`, which runs before `main` and loads the modules from its own folder: `//zipfs:/app/ext` in the zip of a program, or the folder of a bundle with the files on disk. From a folder on disk, `ztcl::wasm package` needs the capability `file`. `extensions.report` writes the findings as text or as JSON. For the mode native, `extensions.buildWith` takes the target and the file `libztcl-runtime.a`, and its result has the path of the linked program in `runtime`: the runtime of the payload.
