# `src/api`: the models of the C APIs

This folder describes the C APIs of ztcl as data. For each function, a model has the name, the parameters, the errors, and the doc text. The C header and the Go and Rust packages come from the model of ztcl, so each function has one description for all three languages.

| File | What it describes |
|---|---|
| `ztcl.zig` | The C API to embed ztcl: `ztcl_new`, `ztcl_eval`, and the others of `ztcl.h`. |
| `speech.zig` | The C API of the module `ztcl::speech`. |
| `dump.zig` | Rows of the table of `zig build api-dump`, for the APIs other than the one of `ztcl.zig`. |

The code that runs is in other folders: `../capi.zig` for ztcl, and `../speech/capi.zig` for speech.

## How it works

The path of `ztcl_set_root(h, "scripts", 7)`:

1. `ztcl.zig` has the entry `set_root`: one parameter `dir` of type `text`, and the errors "cannot open the folder" (1) and "out of memory" (2).
2. The struct `core` of `../capi.zig` has a Zig function of the same name. It gets the handle and a slice, and gives a Zig error.
3. At compile time, `Export` in `../capi.zig` makes the C function from the two. A `text` is a pointer and a length in C, so the export has three parameters. The build stops when the types of the Zig function and of the model differ.
4. At run time, the export makes the slice, calls `core.set_root`, and turns the error into the code of the model.
5. `zig build bindgen` renders the model with the templates of `tools/bindgen/templates/`. The result is `include/ztcl.h` and the Go and Rust packages.

## Where to look

| To change | Open |
|---|---|
| A function of the C API, or a new one | The entry in `ztcl.zig`, and the function of the same name in `core` of `../capi.zig` |
| The doc text in the header and the packages | The `doc` of the entry |
| How a type looks in C | `cTypes`, `CResult`, and `checkModel` in `../capi.zig` |
| How the header or a package looks | `tools/bindgen/templates/` |
| The C API of Tcl, such as `Tcl_EvalEx` | [`../cext/`](../cext/README.md), which has a model of its own |

## What to watch out for

- Do not edit `include/ztcl.h` or the files that bindgen writes. They are not in git.
- In a doc text, `{name}` names another function. Each language writes it in its own form.
- A function with `c_only` is only in the header. The Go and Rust packages do its work in their own code.
- An error of the core function other than `OutOfMemory` gets the first fail of the entry that is no "out of memory". A second such fail never gets out.
- A handle is for one thread at a time.
- The bindings of `ztcl::speech` are written by hand. A change of `speech.zig` needs the same change in `bindings/`.

## How to test it

```sh
zig build test-capi     # the tests of ../capi.zig
zig build api-dump      # writes zig-out/api/ztcl-capi.tsv, the table of the exports
zig build bindgen       # writes the header and the packages
```

`./dev check run bindings` builds and runs `tests/capi/api.c` and the tests of the Go and Rust packages. It needs a C compiler, Go, and Cargo.

## More

- [embedding.md](../../docs/embedding.md) and [sdks.md](../../docs/sdks.md): the API for a user.
- [api-layers.md](../../docs/dev/api-layers.md): why an API is a model and thin adapters.
- [generated.md](../../docs/dev/generated.md): the files that the build makes.
