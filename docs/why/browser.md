# Why ztcl: scripts in the browser

One WebAssembly file runs Tcl in a web page, with the same limits as on a server.

## Who has this problem

You have a web page where people write small scripts: a course, a form with rules, a report, or a playground. A script of a user must not reach your page, and a loop with no end must not hang the browser. Some pages also talk to a device, such as a board on a serial port.

## What people use today

- JavaScript itself, in a worker or a frame.
- Python in WebAssembly (Pyodide).
- A Lua or a JavaScript engine that is compiled to WebAssembly.

## What ztcl gives

| Claim | Proof |
|---|---|
| The same WebAssembly file runs in a web page and in Node.js. | [`wasm-web.mjs`](../../tests/web/wasm-web.mjs) |
| A script stops at the compute limit and at the memory limit of the page. | The checks of the limits in [`wasm-web.mjs`](../../tests/web/wasm-web.mjs) |
| A point procedure gives the same bits and the same compute units as in the native program. | [`wasm-point.mjs`](../../tests/web/wasm-point.mjs) |
| A page can have the shell of ztcl, with its history and its completion. | [`wasm-shell.tcl`](../../tests/web/wasm-shell.tcl) |
| The commands `web::` reach serial, USB, Bluetooth, HID, and MIDI devices and gamepads only in the build for a host page. | [`web-api.mjs`](../../tests/web/web-api.mjs) and [`web-groups.mjs`](../../tests/web/web-groups.mjs) |

## Example

This script runs in this page and in the native `ztcl` program, with the same output:

<!-- run -->
```tcl
proc label {name price} { format "%-8s %6.2f" $name $price }
foreach {name price} {tea 2.5 coffee 3.25} { puts [label $name $price] }
```

```text
tea        2.50
coffee     3.25
```

## The limits of this claim

- The WebAssembly library has no JIT, so a long loop runs slower than in the native program.
- The commands `web::` need the file `ztcl-host.wasm`, and the browser asks the user for each device.
- Threads with shared memory need a page that is cross-origin isolated. [WebAssembly](../webassembly.md) has the headers.
- The library has no files and no sockets.

## Next

- [WebAssembly](../webassembly.md)
- [Tcl in a web page](../dom.md)
- [All Web APIs](../web/README.md)
- [The playground](https://beetlebug.org/ztcl/playground/)
