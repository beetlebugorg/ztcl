# Download

The current release is **1.0.0-beta.27**. Pick your computer below and download one file. It holds the `ztcl` program, the README, and the licenses. [All releases](https://github.com/beetlebugorg/ztcl/releases) has the older versions.

On macOS or Linux, Homebrew is the shortest way:

```sh
brew install beetlebugorg/tap/ztcl
```

## macOS

| Your Mac | The file |
|---|---|
| Apple silicon (M1 or newer) | [ztcl-1.0.0-beta.27-aarch64-macos.tar.gz](https://github.com/beetlebugorg/ztcl/releases/download/v1.0.0-beta.27/ztcl-1.0.0-beta.27-aarch64-macos.tar.gz) |
| Intel | [ztcl-1.0.0-beta.27-x86_64-macos.tar.gz](https://github.com/beetlebugorg/ztcl/releases/download/v1.0.0-beta.27/ztcl-1.0.0-beta.27-x86_64-macos.tar.gz) |

The Apple menu, **About This Mac**, tells which one you have: "Chip: Apple M…" is Apple silicon.

```sh
tar -xzf ztcl-1.0.0-beta.27-aarch64-macos.tar.gz
mkdir -p ~/.local/bin
cp ztcl-1.0.0-beta.27-aarch64-macos/ztcl ~/.local/bin/
ztcl --version
```

## Windows

| Your PC | The file |
|---|---|
| Windows 10 or 11, x86-64 | [ztcl-1.0.0-beta.27-x86_64-windows.zip](https://github.com/beetlebugorg/ztcl/releases/download/v1.0.0-beta.27/ztcl-1.0.0-beta.27-x86_64-windows.zip) |

In PowerShell:

```powershell
Expand-Archive ztcl-1.0.0-beta.27-x86_64-windows.zip $env:LOCALAPPDATA\Programs
$dir = "$env:LOCALAPPDATA\Programs\ztcl-1.0.0-beta.27-x86_64-windows"
[Environment]::SetEnvironmentVariable("Path", "$env:Path;$dir", "User")
```

Open a new terminal, then run `ztcl --version`.

## Linux

| Your computer | The file |
|---|---|
| x86-64 (most PCs) | [ztcl-1.0.0-beta.27-x86_64-linux-musl.tar.gz](https://github.com/beetlebugorg/ztcl/releases/download/v1.0.0-beta.27/ztcl-1.0.0-beta.27-x86_64-linux-musl.tar.gz) |
| arm64 (a Raspberry Pi 4 or 5 with a 64-bit OS, other ARM boards) | [ztcl-1.0.0-beta.27-aarch64-linux-musl.tar.gz](https://github.com/beetlebugorg/ztcl/releases/download/v1.0.0-beta.27/ztcl-1.0.0-beta.27-aarch64-linux-musl.tar.gz) |

`uname -m` tells which one you have: `x86_64` or `aarch64`. The program needs no other package, on each distribution.

```sh
tar -xzf ztcl-1.0.0-beta.27-x86_64-linux-musl.tar.gz
mkdir -p ~/.local/bin
cp ztcl-1.0.0-beta.27-x86_64-linux-musl/ztcl ~/.local/bin/
ztcl --version
```

## Then

Run a script with `ztcl script.tcl`. The [quick start](quickstart.md) has a first program. For windows and widgets, use [ztk](https://beetlebug.org/ztk/download/): it holds ztcl.

## In a web page

`npm install @beetlebug/ztcl` puts ztcl in your page or in Node.js ([Install](install.md#npm)). The file [ztcl-1.0.0-beta.27-wasm.tar.gz](https://github.com/beetlebugorg/ztcl/releases/download/v1.0.0-beta.27/ztcl-1.0.0-beta.27-wasm.tar.gz) of the release has the same WebAssembly build without npm.

## The other files of a release

A release has about 30 files. You need none of these to run ztcl:

| Files | What they are for |
|---|---|
| `libztcl-…` and `libztcl8.6-…` | The library, for a program in C, Go, or Rust, or for a Tcl C extension ([Programs and SDKs](sdks.md)). |
| `ztcl-runtime-…` and `ztcl-runtimes-….json` | The runtimes for `ztcl build`, which downloads them for you. The `speech` runtimes add speech to text. |
| `….symbols.tar.gz` | The debug data of the Linux programs and libraries, to read a crash report ([A crash of ztcl](debugging.md#a-crash-of-ztcl)). |
| `SHA256SUMS` | The SHA-256 of each file. Check a download with `sha256sum -c SHA256SUMS --ignore-missing` (on macOS, `shasum -a 256 -c SHA256SUMS --ignore-missing`). |
| `SHA256SUMS.sig` | The Ed25519 signature of `SHA256SUMS` by the owner of ztcl, from 1.0.0-beta.29 on. |
