# CSV

This folder reads and writes CSV text (RFC 4180) for the command `ztcl::csv`. It also has the tcllib names, such as `csv::split` and `csv::join`.

`ztcl::csv read` works in two steps. First, `index` in [index.zig](index.zig) scans the text 64 bytes at a time and notes where each field ends, ignoring separators inside quotes. Then `read` in [cmd.zig](cmd.zig) cuts the fields at those places, removes the quotes, and makes a list of rows. With `-header 1`, each row is a dict with the names of the first row as its keys.

| To change | Open |
|---|---|
| A subcommand, an option, or the quoting rules | [cmd.zig](cmd.zig) |
| The tcllib names | [compat.tcl](compat.tcl) |
| How field ends are found | [index.zig](index.zig) |

`index.zig` has a fast form and a simple form (`scalar`) that must agree. A test in the same file compares them, so change both. A misplaced quote is an error with its row and column, and `compat.tcl` is written from the manual page of tcllib, with no code from it.

`zig build test` runs the test of the index. The tests of the commands are a Tcl script:

```sh
zig-out/bin/ztcl tests/stdlib/csv.test
```

[The module page](../../docs/modules/csv.md) has the full description of the commands.
