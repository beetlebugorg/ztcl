# Why ztcl: scripts in the browser

A web page gets a script language for its readers, with the compute limit and the memory limit of the native program.

## Who has this problem

Your page has users who write code: a course, a report with formulas, or a tool with macros. JavaScript from a user can do each thing that the page can do. You want a language that gets only what the page gives it, and a loop with no end must not stop the page.

## What people use today

- JavaScript itself, in a worker or a sandboxed frame.
- Pyodide, which is Python in WebAssembly.
- A Lua or a JavaScript engine that is compiled to WebAssembly.

## What ztcl gives

| Claim | Proof |
|---|---|
| The library is one WebAssembly file, and it runs in a web page and in Node.js. | [`tests/web/wasm-web.mjs`](../../tests/web/wasm-web.mjs), and the table `browser-size` of [`tools/bench/why-numbers.tcl`](../../tools/bench/why-numbers.tcl) in [The numbers](#the-numbers) |
| The compute limit and the memory limit stop a script in the page. | [`tests/web/wasm-web.mjs`](../../tests/web/wasm-web.mjs): `compute limit reached` and `the script used too much memory` |
| A point proc gives the same bits and the same count of compute units as the native program. | [`tests/web/wasm-point.mjs`](../../tests/web/wasm-point.mjs) |
| `ztcl::tensor` gives the same bits as the native program. | [`tests/web/wasm-tensor.mjs`](../../tests/web/wasm-tensor.mjs) |
| A page can give its readers the shell of ztcl. | [`tests/web/wasm-shell.tcl`](../../tests/web/wasm-shell.tcl) |
| The commands `web::` reach serial ports, USB, Bluetooth, HID, MIDI, and gamepads, and only in `ztcl-host.wasm`, for a group that the page allows. | [`tests/web/web-api.mjs`](../../tests/web/web-api.mjs) and [`tests/web/web-groups.mjs`](../../tests/web/web-groups.mjs), with fake devices |

## Example

This script runs in this page and gives the output that the `ztcl` program gives:

<!-- run -->
```tcl
set text "the quick brown fox jumps over the lazy dog the end"
foreach word [split $text] {dict incr count $word}
foreach {word n} [lsort -stride 2 -index 1 -integer -decreasing $count] {
    if {$n > 1} {puts "$word: $n"}
}
puts "sum of squares: [tcl::mathop::+ {*}[lmap i [lseq 1 to 10] {expr {$i ** 2}}]]"
```

```text
the: 3
sum of squares: 385
```

## The numbers

[//]: # (numbers browser-size)

| File | Version | Bytes |
|---|---|---:|
| `ztcl.wasm` | ztcl 1.0.0-beta.26 | 4,311,374 |
| `ztcl.wasm` with `gzip -9` | ztcl 1.0.0-beta.26 | 1,494,559 |

Measured on 2026-12-22.

[//]: # (end numbers)

`tools/bench/why-numbers.tcl browser-size` makes the table.

## The limits of this claim

- WebAssembly has no JIT and no `coroutine`.
- `ztcl.wasm` has no files of the computer, no sockets, and no `clock`.
- The commands `web::` need `ztcl-host.wasm`, and not each browser has each device API ([Support by browser](../web/README.md#support-by-browser)). The browser asks the user before a page gets a device.
- The full set of thread commands needs `ztcl-threads.wasm` and a page with cross-origin isolation. Another page has the smaller set of `ztcl-async.wasm`.

## Next

- [WebAssembly](../webassembly.md): the npm package, the JavaScript module, and the options.
- [Tcl in a web page](../dom.md)
- [Web APIs](../web/README.md)
- [The playground](https://beetlebug.org/ztcl/playground/)
