# Language bindings

With these packages, a program in Go, Rust, or C can use ztcl. There are two sets: `ztcl`, the Tcl interpreter, and `speech`, the speech-to-text engine. Each package is a thin layer over a C library that you build first.

| Folder | Language | Library |
|---|---|---|
| `go/ztcl`, `rust/ztcl` | Go, Rust | `libztcl-embed` (`zig build embed`) |
| `go/speech`, `rust/speech` | Go, Rust | `libztcl-speech` (`zig build libspeech`) |
| `c/ztcl/speech.h` | C | `libztcl-speech` |

The C header of the interpreter is `ztcl.h`. `zig build embed` makes it in `zig-out/include/`.

## How it works

A Go program calls `in.Eval("expr {6 * 7}")`:

1. `Eval` in the Go package passes the text to the C function `ztcl_eval`.
2. `src/capi.zig` has that function. It runs the script and keeps the result.
3. The Go code copies the result into a Go string, `42`, or into an error.

No person writes that Go code. `src/api/ztcl.zig` has one list with each function, its parameters, and its doc text. `zig build bindgen` fills the templates of `tools/bindgen/templates/` from the list. This gives the C header, the Go package, and the Rust crate.

The speech packages are different: they are written by hand.

## Where to look

| To change | Open |
|---|---|
| A function of the interpreter API | `../src/api/ztcl.zig` for the list, and `../src/capi.zig` for the code |
| How the Go or Rust code looks | `../tools/bindgen/templates/` |
| A function of the speech API | `../src/speech/capi.zig`, `c/ztcl/speech.h`, `go/speech/speech.go`, and `rust/speech/src/lib.rs` |
| How Rust finds the library | `build.rs` of the crate |

## What to watch out for

- `go/ztcl/ztcl.go` and `rust/ztcl/src/lib.rs` are generated, and git ignores them. A fresh checkout does not have them, so the Go and Rust tests do not compile there. Run `zig build bindgen` first. The tag of a release has the files.
- A change of the speech API needs the same change in four files by hand.
- An SDK of a release has a copy of these folders (`tools/release/runtimes.tcl`), so a file that you add to a package goes to users.

## How to test it

This check builds the library, makes the bindings, and runs the C, Go, and Rust tests:

```sh
./dev check run bindings
```

By hand, from the root of the repository:

```sh
zig build embed bindgen
CGO_CFLAGS="-I$PWD/zig-out/include" CGO_LDFLAGS="-L$PWD/zig-out/lib" go -C bindings/go test ./ztcl
ZTCL_LIB_DIR=$PWD/zig-out/lib cargo test --manifest-path bindings/rust/ztcl/Cargo.toml
```

The speech tests that load a model need `ZTCL_SPEECH_MODEL`, a model folder with a `sample.wav`. They pass or skip with no model.

## Read more

- [Embedding](../docs/embedding.md): the API with examples in each language
- [Programs, SDKs, and runtimes](../docs/sdks.md): what a release contains
- [`ztcl::speech`](../docs/modules/speech.md)
