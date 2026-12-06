# Real-world tasks

Programs that do a whole task, as a user of Tcl writes them, with no
package and no input file: each one makes its input with a fixed
generator, so it gives the same output in each run and in each
interpreter (#242). `tools/bench/bench.tcl` runs them on ztcl and on each
tclsh, and gives a time only when the outputs are the same:

```sh
zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench.tcl \
    --tclsh 8.6=PATH --tclsh 9.0=PATH --tclsh 9.1=PATH bench/real/*.tcl
```

| Task | What it does |
|---|---|
| `forth.tcl` | A small Forth interpreter: a compiler to a list of instructions, and a loop that runs them. The program counts the primes below 30,000 and sums Collatz steps. |
| `graph.tcl` | Dijkstra's shortest paths with a binary heap in a list, and a breadth-first search, on a grid graph of 40,000 nodes. |
| `hash.tcl` | SHA-256 in pure Tcl, as tcllib's `sha2` is without its C code, over 2,000 messages, and a URI parser (RFC 3986, appendix B) over 20,000 URIs. |
| `markdown.tcl` | Markdown to HTML: headings, lists, code blocks, quotes, emphasis, code spans, and links, over 400 documents. |

A task uses only what Tcl 8.6, 9.0, and 9.1 do the same way. For
example, `hash.tcl` reads a hex word with `scan %llx`: `scan ffffffff
%x` is 4294967295 in Tcl 8.6 and -1 in Tcl 9.1.
