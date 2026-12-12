# Commands in Rust

A project can have commands of Tcl that are written in Rust. Put a crate in a folder of the project. `ztcl run` and `ztcl build` compile it to WebAssembly with cargo, put the module in the program, and load it before `main`. A command of the crate is a command of Tcl in the namespace `::rust`.

The module runs in the wasm engine of ztcl, as a C package of [`ztcl::wasm package`](modules/wasm.md) does. One module works on each target, so `ztcl build --target T` needs no Rust toolchain for T. Commands in Go come in a later version (ztcl#2379).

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

## The key extensions

With no key `extensions`, each folder of the project with a `Cargo.toml` (the folder of the project and the folders right under it, not `build`, `target`, or a hidden folder) is an extension with the default values. The key gives the list:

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
| `mode` | `wasm`, the default. `native` comes later. |
| `namespace` | The namespace of the commands: `::rust` by default, `::go` for Go. `{}` puts them in the global namespace. |
| `names` | Pairs of the name in the crate and the name in Tcl. |
| `helper` | `1` for a crate that may register no command. |

## What a module can do

A module runs in the sandbox of the program. Its `println!` goes to the standard output, and `eprintln!` to the standard error. It has no files, sockets, or clock of the host. The limits of the interpreter apply to the scripts that it runs with `ztcl::eval`.

## The cache

`ztcl run` and `ztcl build` keep each module in `build/ext/cache`, under the SHA-256 of `Cargo.toml`, `Cargo.lock`, and the sources of `src`. A run with no change of the crate runs no cargo. cargo writes its build into `build/ext`.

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

### bin-crate

The crate is a program, with `fn main` in `src/main.rs`, or has no `crate-type = ["cdylib"]`. Add the section `[lib]` to `Cargo.toml` and put the commands in `src/lib.rs`.

### no-sdk

`Cargo.toml` names no SDK. Add the line of `ztcl-ext` to `[dependencies]`.

### no-commands

The crate has no `ztcl::commands!` and no `ztcl::register`, or its module registers no command when it loads. The fix names the functions of the crate that have the signature of a command. A crate that only helps another one gets `helper 1` in the key `extensions`.

### not-listed

A warning: a function has the signature of a command, and `ztcl::commands!` does not name it.

### two-lists

The crate calls `ztcl::commands!` more than one time. Each call defines the same exports, so cargo stops. Put each command in one call.

### signature

A function of `ztcl::commands!` has another signature than `fn(args: &[&str]) -> R`. The finding names the function and its parameters.

### clash

A command has the name of a command that the namespace has already, such as `list` in the global namespace. Give it another name with `names`, or keep the default namespace.

### not-yet

The entry asks for Go or for the mode `native`, which this version does not build.

### no-cargo

The build cannot run `cargo`. Install Rust from rustup.rs.

### no-target

Rust has no standard library for `wasm32-wasip1`. Run `rustup target add wasm32-wasip1`.

### compile

cargo stopped with an error. The finding has the end of its output.

### load

The module does not load in the wasm engine of ztcl.

## For a bundler

The module `ztcl` of the package of ztcl has the build, so a program such as `ztk bundle` needs no `ztcl` program: `extensions.plan` gives the extensions of a project, and `extensions.build` gives the entries of the payload and the findings. The entries are the modules, `ext/NAME.wasm`, and the script `ext/load.tcl`, which loads them below `//zipfs:/app` and runs before `main`. `extensions.report` writes the findings as text or as JSON.
