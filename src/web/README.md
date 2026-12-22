# Browser device APIs in Tcl

Tcl scripts in a web page can use USB, Bluetooth, MIDI, HID devices, and game controllers. This folder has the Tcl commands for them, such as `web::hid::request`. Each file is a thin layer over the general commands `web::call`, `web::get`, and `web::on`, which reach the JavaScript objects of the browser.

A page grants each group by name, for example `allow: ["web:hid"]`. Without the grant, the commands of the group do not exist.

## How it works

A script calls `web::hid::request -vendor 0x1234 -command show`:

1. The page made the interpreter with `allow: ["web:hid"]`. At that time `web/ztcl.mjs` called `ztcl_web_lib`, and `loadLib` in `src/wasmweb.zig` ran `common.tcl` and then `hid.tcl`.
2. `web::hid::request` in `hid.tcl` checks its options with `web::lib::options`, and calls `web::call` for `requestDevice` of `navigator.hid`.
3. `src/wasmweb.zig` passes the call to `web/ztcl-web.mjs`, which calls the browser. The browser shows its device list.
4. The user picks a device. The event loop runs `show ok VALUE`, or `show error MESSAGE` when it fails.

## Where to look

| To change | Open |
|---|---|
| The commands of one group | `bluetooth.tcl`, `gamepad.tcl`, `hid.tcl`, `midi.tcl`, or `usb.tcl` |
| Option parsing and the "no such API" error | `common.tcl` |
| Which file belongs to which grant | `../wasmweb.zig`: `libs` |
| The JavaScript side | `../../web/ztcl-web.mjs` |
| Which members of an API a script may reach | The `.webidl` files in `../../tools/wasm/webidl/idl/` |

Web Serial has no file here. Its commands are native, in `src/wasmweb.zig`. The WebSocket group uses `src/lib/websocket.tcl`.

## What to watch out for

- The files are part of the `.wasm` file (`@embedFile`). Run `zig build wasm-host` after a change.
- The bridge calls only the members in the table from the Web IDL files. A new method needs its line in the `.webidl` file of the group. The name of that file is the name of the group.
- `common.tcl` runs again before each granted group, so it must be safe to run more than once.
- Browser calls give their answer later. Without `-command`, an error goes to the error handler of the page.
- `web::get` returns objects as handles. Release the ones that you make in a loop, as `gamepad.tcl` does.
- A new command needs an entry in `docs/reference/`. The check `ref-coverage-web` looks for it.

## How to test it

```sh
zig build wasm-host
node tests/web/web-groups.mjs zig-out/lib/ztcl-host.wasm
```

The test uses fake devices, so it needs no hardware.

## Read more

- [Web APIs](../../docs/web/README.md): the guide for each group, and the browsers that support it
- [`web::`](../../docs/modules/web.md): the general commands
- [The design of the bridge](../../docs/dev/web-api-tasks/README.md)
