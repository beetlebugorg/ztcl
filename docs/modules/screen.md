# Module `ztcl::screen`

`ztcl::screen capture` takes a picture of the screen, of one display, or of one window, and gives the path of a PNG file, or its bytes with `-data`. `ztcl::screen displays` lists the displays.

```tcl
# The whole desktop, as a PNG file of the temp folder.
set png [ztcl::screen capture]

# The user picks the area; the script gets the bytes.
set bytes [ztcl::screen capture -interactive -data]

# The top left part of the first display.
set id [dict get [lindex [ztcl::screen displays] 0] id]
ztcl::screen capture -display $id -region {0 0 800 600} -file shot.png
```

The command is not a package: it exists when the embedder turns on the capability `screen` (`--allow screen` of the `ztcl` program, or `allow screen` of a project), and it is absent otherwise. A child interp has it only when its parent has it. The capability is the first gate. The consent of the system is the second: the dialog of the portal, the Screen Recording permission of macOS, or the picker of the browser.

`-file PATH` goes through `file` and its root folder, so it needs the capability `file` too. With no `-file` and no `-data`, the picture of the portal is the file that the portal wrote, and another picture goes to a new file of the temp folder of the host.

## Platforms

| Platform | Backend | Consent | State |
|---|---|---|---|
| Linux, Wayland | The Screenshot portal (`org.freedesktop.portal.Screenshot`) | The dialog of the portal | Done |
| Linux, X11 | GetImage of the X11 protocol on the socket of `$DISPLAY`, and the monitors of RandR 1.5, with no library | None | Done |
| Windows | GDI: `BitBlt` of the desktop or of a display, and `PrintWindow` of a window, with the monitors of `EnumDisplayMonitors` | None | Done, with no `-interactive` |
| Windows, `-interactive` | Windows.Graphics.Capture and its picker | The picker of Windows | Planned |
| Web | `getDisplayMedia`, one frame, with `-command`, in `ztcl-host.wasm` with `allow: ["screen"]` | The picker of the browser | Done |
| macOS | ScreenCaptureKit (macOS 14 and later), with `CGDisplayCreateImage` and `CGWindowListCreateImage` as the fallback | Screen Recording in System Settings | Done, with no `-interactive` |
| Android | MediaProjection | The dialog of MediaProjection | Planned |
| iOS | Only the screen of the app itself, in ztk, with `-command`: iOS has no capture of the system | None | Done, in the iOS host of ztk |

A platform with no backend gives the error `ZTCL SCREEN UNSUPPORTED`.

On Windows, `-window` takes the HWND of a window as a count, `-display` the name of a display such as `\\.\DISPLAY1`, and each size is in pixels of the device: the thread is DPI aware during the call. `displays` gives the `scale` of each display from its DPI.

On macOS, `-display` takes the id of `displays`, a CGDirectDisplayID such as `1`, and `-window` takes a CGWindowID, the `kCGWindowNumber` of `CGWindowListCopyWindowInfo`. Each size is in pixels: a display of scale 2 gives a picture twice its size in points. The whole desktop puts the picture of each display at its place. The program needs the Screen Recording permission of macOS (System Settings > Privacy & Security > Screen & System Audio Recording). With no permission, `capture` gives `ZTCL SCREEN DENIED` and opens no dialog: the user turns on the permission for the program, often the terminal, and starts it again.

On Linux, `capture` uses the portal on Wayland (`$WAYLAND_DISPLAY`), with `-interactive`, and when `$DISPLAY` is not set. Otherwise it speaks X11. A desktop with no portal falls back to X11. The portal takes the whole desktop, so `-display` and `-window` need X11; on Wayland, a window of Xwayland is the only kind of window that X11 sees. `displays` reads RandR of `$DISPLAY`, which Xwayland also gives.

## A result later

On the web, iOS, and Android a picture waits for the user, so `capture` needs `-command SCRIPT` there. The command gives at once, and the event loop runs SCRIPT with one more word: `result VALUE`, or `error MESSAGE code CODE`.

```tcl
ztcl::screen capture -data -command {apply {{r} {
    if {[dict exists $r error]} {puts "no picture: [dict get $r error]"; return}
    set f [open shot.png wb]
    puts -nonewline $f [dict get $r result]
    close $f
}}}
```

`-command` works on Linux and Windows too: the picture comes first, and the script runs in the event loop. It needs the capability `event`. A host of its own gives the picture through the entry `screenshot` of `Interp.hosts.device` (`src/device.zig`): it ends the job once, from any thread, with `done` and the bytes of a PNG, or with `failed` and a code. ztk fills it on iOS and Android; `ztcl-host.wasm` fills it for the page, which runs `getDisplayMedia` and draws one frame on a canvas. A page gives its own picture with the option `screen` of `Interp.create`, a function that gives the bytes of a PNG. On the web there is no temp folder: with no `-file` the result is the bytes.

## Errors

| Code | When |
|---|---|
| `ZTCL SCREEN DENIED` | The system or the user refuses. |
| `ZTCL SCREEN CANCELED` | The user closes the picker of `-interactive`. |
| `ZTCL SCREEN UNSUPPORTED` | The platform cannot do it: no display, no portal and no X11, or an option that the backend does not have. |
| `ZTCL SCREEN TIMEOUT` | No answer within `-timeout`: 5,000 ms by default, 60,000 ms with `-interactive`. |
| `ZTCL SCREEN NOWINDOW` | The window of `-window` is not there or not shown. |
| `ZTCL SCREEN NODISPLAY` | `displays` does not give the id of `-display`. |

`ztcl::linux::screenshot` stays, with its options and its codes `DBUS *`, under the capability `linux`.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::screen)
[//]: # (end commands)
