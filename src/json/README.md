# JSON

This folder reads and writes JSON for Tcl. An object becomes a dict and an array becomes a list. The commands are `ztcl::json` and the tcllib names `json` and `json::write`, so older scripts keep working.

The parser is built for speed. It uses the method of simdjson, which looks at 64 bytes at a time.

## How it works

Follow `ztcl::json parse {{"a": [1, 2]}}`:

1. `cmdParse` in [cmd.zig](cmd.zig) reads the options and calls `parse` in [build.zig](build.zig).
2. Stage 1 ([index.zig](index.zig)) scans the text and writes down the position of each bracket, colon, and comma, and of the start of each value. It skips what is inside strings and checks the UTF-8 on the way.
3. Stage 2 (`Parser` in [build.zig](build.zig)) jumps from position to position, checks the grammar, and makes the Tcl values. The small functions that run for each value are in [walk.zig](walk.zig).
4. Decimal numbers go through [number.zig](number.zig), which gives the exact double in nearly every case and hands the rest to the standard library.

`ztcl::json get` runs the same two stages, and makes only the value at the end of the path.

Writing goes the other way, in [encode.zig](encode.zig). Tcl values have no visible type, so the caller gives the type of each value, with a schema or a typed tree.

## Where to look

| To change | Open |
|---|---|
| A subcommand or an option | [cmd.zig](cmd.zig) |
| Which values the parser makes, or an error message | [build.zig](build.zig) and [walk.zig](walk.zig) |
| Schemas, `-auto`, and the layout of `pretty` | [encode.zig](encode.zig) |
| The tcllib names | [compat.tcl](compat.tcl) |
| The scan of the text | [index.zig](index.zig) |

## What to watch out for

- Edit `walk.zig`, never [walk_wasm.zig](walk_wasm.zig). The second file is a copy without the function alignment, for WebAssembly. Make it again with the command below. A unit test fails when the two differ.
- `index.zig` has two forms, with vectors and with a plain loop. They must give the same result.
- The nesting of the input uses no native stack. Keep the explicit stack of open containers.
- The parser pays compute units and checks the memory limit after each chunk of input. A new loop over the input must do the same.
- An AVX2 build of stage 1 is in `src/crypto/x86_json.zig`. It compiles the body of `index.zig`, so there is no second copy to edit.

## How to test it

```sh
zig build test                                   # tests.zig and the test blocks
zig build json-index-test                        # stage 1 alone
zig-out/bin/ztcl tests/stdlib/json.test          # the commands, from Tcl
zig build json-fuzz -- --seconds 60              # compared with std.json
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/json-walk-wasm.tcl   # after an edit of walk.zig
```

## Read more

- [The module page](../../docs/modules/json.md), with the differences from tcllib
- [The tasks of the parser](../../docs/dev/stdlib-tasks/04-json-parse.md) and [of the commands](../../docs/dev/stdlib-tasks/05-json-api.md)
- [The sources](../../docs/references/stdlib.md)
