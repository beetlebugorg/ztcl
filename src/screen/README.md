# Screenshots

This folder is the command `ztcl::screen`. It takes a picture of the screen, a display, or one window, and gives a PNG. It has one backend for each desktop system, and it lets the host of a web or phone app supply the picture.

The command is behind the capability `screen`. It is off by default.

## How it works

Take `ztcl::screen capture -region {0 0 200 100} -file a.png` on Linux with X11:

1. `cmd.zig`: `capture` reads the options with `parse`, and calls `captureNow`.
2. `x11Capture` connects to the X server with `x11.zig` and gets the pixels of the root window as RGBA.
3. `finish` crops them with `crop` of `png.zig`, makes the PNG with `encode`, and writes the file through the root folder of the interpreter.

On Wayland, `captureNow` asks the Screenshot portal of the desktop, which writes a PNG file. Windows uses `win.zig`, and macOS uses `mac.zig`.

On the web, iOS, and Android, the user must agree first, so the picture comes later. There the script gives `-command`. `async.zig` starts a job and hands it to the host (`screenshot` of `src/device.zig`). The host ends the job with `done` or `failed`, and the event loop then runs the script.

## Where to look

| To change | Open |
|---|---|
| An option or an error message | `cmd.zig`: `parse` and `capture` |
| Which backend Linux uses | `cmd.zig`: `captureNow` |
| The capture on one system | `x11.zig`, `win.zig`, or `mac.zig` |
| Reading, writing, or cropping a PNG | `png.zig` |
| `-command`, the deadline, and the host | `async.zig` |

## What to watch out for

- A job has two owners, the interpreter and the host, and the last one frees it. The host must end each job exactly once, also when it answers after the deadline. It can do so from any thread.
- The bytes of a job go away before the script reads its result. `finishPng` makes a copy for this reason.
- The X server and the portal are not trusted. `x11.zig` and `png.zig` check each length before they use it. Keep that when you add a request or a chunk.
- `-file` needs the capability `file` too, and stays in the root folder.
- On macOS, a missing Screen Recording permission gives the error DENIED. No system dialog opens.
- `mac.zig` loads the system functions at run time, so the build needs no SDK.

## How to test it

```sh
zig build test
zig build wasm wasm-host && node tests/web/wasm-screen.mjs zig-out/lib/ztcl-host.wasm
```

`tests.zig` uses a fake X server and a fake macOS backend, and takes a real picture only when the host has Xvfb. The Node.js test uses a fake browser API.

## Read more

- [`ztcl::screen`](../../docs/modules/screen.md): the options and the errors for a user
