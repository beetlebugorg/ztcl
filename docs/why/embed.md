# Why ztcl: embed a script language in your program

A program in Zig, C, or JavaScript gets a script language for its users, and a script reaches only what the program gives it.

## Who has this problem

Your program has users who want to change what it does: a game with mods, an editor with macros, or a server with rules. A new release for each wish is too slow. The program needs a small language that its users can write, with limits that the program sets.

## What people use today

- Lua.
- A JavaScript engine, such as QuickJS or V8.
- Python, with its C API.
- Tcl, with its C library.

## What ztcl gives

| Claim | Proof |
|---|---|
| The library builds from source with Zig. The default build has one dependency, libghostty-vt, for the module `ztcl::vt`. SQLite is a second one, only in a build with `-Dmod-sqlite=true`. | [`build.zig.zon`](../../build.zig.zon) |
| The C API is one header, `ztcl.h`. | [`src/capi.zig`](../../src/capi.zig): `capi: eval, result, output, and errors` |
| The same interpreter runs in WebAssembly, with a JavaScript module. | [`tests/web/wasm-web.mjs`](../../tests/web/wasm-web.mjs) |
| With no capability on, no command reaches the host. `puts` goes to a callback of the program. | [`src/capi.zig`](../../src/capi.zig): `capi: no command reaches the host` |
| The program sets a compute limit for each interpreter, and the limit stops a loop. | [`src/capi.zig`](../../src/capi.zig): `capi: the compute limit stops a loop` |
| A fresh interpreter has a small cost. | The table `embed-interp` of [`tools/bench/why-numbers.tcl`](../../tools/bench/why-numbers.tcl), in [The numbers](#the-numbers) |

## Example

A user of a shop program writes this rule:

<!-- run -->
```tcl
proc discount {customer total} {
    if {[dict get $customer years] >= 5} {return [expr {$total * 0.10}]}
    if {$total > 200} {return [expr {$total * 0.05}]}
    return 0
}

foreach {name years total} {Ada 7 120.0  Grace 1 260.0  Alan 2 80.0} {
    set off [discount [dict create name $name years $years] $total]
    puts [format "%-6s %7.2f  discount %5.2f" $name $total $off]
}
```

```text
Ada     120.00  discount 12.00
Grace   260.00  discount 13.00
Alan     80.00  discount  0.00
```

The program in Zig sets the limits, reads the rule, and calls it. [Embed in Zig](../embedding.md) has the API:

```zig
var it: ztcl.Interp = undefined;
try it.init(gpa);
defer it.deinit();
it.compute_limit = 1_000_000;
it.mem_limit = 64 << 20;
_ = try it.eval(rule);
const off = try it.eval("discount {name Ada years 7} 120.0");
```

## The numbers

[//]: # (numbers embed-interp)

| Fresh interpreter | Value |
|---|---:|
| Make it and free it | 147.3 µs |
| Make it, run `expr {6 * 7}`, and free it | 144.0 µs |
| The heap that the memory limit counts | 181.4 KiB |
| The resident memory of the process for each live interpreter | 176.6 KiB |

Intel Core i7-6700K @ 4.00GHz, Linux 7.3.6, 2026-12-22. Load average at the start: 8.18. The times are the medians of 1,000 interpreters, in a ReleaseFast build.

[//]: # (end numbers)

`tools/bench/why-numbers.tcl embed-interp` makes the table from `bench/interp_cost.zig`. The computer did other work during the run, as the load average shows.

## The limits of this claim

- ztcl is in beta, and the Zig API and the C API can change.
- An `Interp` must not move after `init`.
- A new interpreter has no compute limit and no memory limit until the program sets them.
- libztcl is another library: it has the C API of Tcl, for a C program that is written for Tcl. It does not have each function of that API.

## Next

- [Embed in another program](../usecases/embed.md): Zig, C, and JavaScript.
- [Embed in Zig](../embedding.md)
- [Programs and SDKs](../sdks.md): the SDK for C, Go, and Rust.
- [The C library (libztcl)](../libztcl.md)
- [WebAssembly](../webassembly.md)
