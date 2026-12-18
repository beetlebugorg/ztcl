# Services of TclOS (draft)

A program for TclOS is a script that a person or a model writes from a prompt. This page gives the services that such a program can use, and the rules for the model that writes it. The model reads this page at each build, so the page is written for the model and for people.

Status: draft. Nothing on this page is built yet.

## Contents

- [Rules of the design](#rules-of-the-design)
- [The manifest](#the-manifest)
- [The services](#the-services)
- [Errors](#errors)
- [WebAssembly](#webassembly)
- [Updates](#updates)
- [Rules for the model](#rules-for-the-model)
- [Example: a drum machine](#example-a-drum-machine)
- [Open questions](#open-questions)

## Rules of the design

1. **Standard Tcl and Tk first.** The model writes the most correct code with the commands of Tcl and Tk, because its training data has them. A service uses a standard command when one exists. A new command comes only where Tcl and Tk have none.
2. **One shape for each new service.** `open` gives a handle, the commands take the handle, and `close` ends it. Events come through `bind` and `fileevent`, as in Tk.
3. **Nothing by default.** The manifest of a program names the services that it needs. The user grants them at the first run. Each service is a capability of ztcl: a service that is not granted has no command in the interpreter.
4. **Standard formats.** Programs share files only in standard formats: WAV, MP3, PNG, JPEG, PDF, JSON, CSV, and UTF-8 text. A file that one program makes opens in each other program.
5. **Clear errors.** Each failure is an error with an `errorCode` that the program can trap. TclOS catches an error that the program does not trap, and sends it back to the model for the next build.
6. **One model, two languages.** One model of each service makes its Tcl commands and its WebAssembly interface, so the two cannot differ.

[↑ Contents](#contents)

## The manifest

Each program comes with a manifest. TclOS makes the interpreter of the program with only the capabilities of the manifest. A child interpreter never has more capabilities than its parent.

```json
{
  "name": "drum-machine",
  "version": 1,
  "lang": "tcl",
  "entry": "main.tcl",
  "prompt": "a drum machine I can play with a USB controller",
  "services": {
    "display": {},
    "audio.out": { "rate": 48000, "channels": 2 },
    "input": { "kinds": ["gamepad", "keyboard"] },
    "store": { "scope": "own" }
  }
}
```

- `prompt` stays with the program, so that a new prompt can change it or make it again.
- `store.scope` is `own` (the folder of the program) or `shared` (the library of the user, in typed folders).
- `net.hosts` limits the network to a list of hosts: `"net": { "hosts": ["api.example.com"] }`.

[↑ Contents](#contents)

## The services

| Service | Commands | New? |
|---|---|---|
| display | `.`, `toplevel`, `wm attributes . -fullscreen 1`, and the widgets and the canvas of ztk | No |
| timer | `after`, `after idle`, `after cancel` | No |
| store | `open`, `read`, `puts`, `glob`, and `file`, inside the folder of the program | No |
| pick and save | `tk_getOpenFile` and `tk_getSaveFile`, inside the shared library, with a filter of the type | No |
| ask | `tk_messageBox`, and one dialog for a text or a choice | One dialog |
| net | `http::geturl` (TLS by default), inside the list of hosts | No |
| keys and pointer | `bind` | No |
| gamepad | `bind` with new virtual events | New events |
| audio | `audio` | New |
| Bluetooth | `bt` | New |

### Display

The program draws in `.` with ztk, as an ordinary Tk app does.

```tcl
wm attributes . -fullscreen 1
wm title . "Drums"
```

### Gamepad

A gamepad sends virtual events to the window with the focus, so all input goes through `bind`:

```tcl
bind . <<PadButton>> {press %d %s}   ;# %d: the button, %s: down or up
bind . <<PadAxis>>   {move %d %x}    ;# %x: the value, -1.0 to 1.0
bind . <<PadAttach>> {status "Controller ready"}
bind . <<PadDetach>> {status "Plug the controller in again"}
```

### Audio

TclOS has a mixer. A script does not fill each buffer: one slow frame, or one pause of the collector, can leave the buffer empty, which gives a click. So the script starts and stops voices at the rate of its events:

```tcl
set out [audio open out -rate 48000 -channels 2]
set v [audio play $out kick.wav]         ;# a voice; any standard format
audio level $out $v 0.8
audio stop $out $v
audio close $out
```

A program that makes its own samples writes them to a stream, which is a channel with a deep buffer, as a socket is:

```tcl
set s [audio stream $out -format f32]
fileevent $s writable [list fill $s]
```

DSP, codecs, and physics go into WebAssembly.

`audio open in` gives the same commands for input, with `fileevent readable`.

### Bluetooth

```tcl
set b [bt open]
bt scan $b -seconds 5     ;# a list of {addr name kind}
bt connect $b $addr
bt close $b
```

A HID device that pairs over Bluetooth comes through `bind`, as a gamepad or a keyboard. It does not come through `bt`.

[↑ Contents](#contents)

## Errors

Each failure has an `errorCode`. The standard codes of Tcl stay, such as `POSIX ENOENT`. The codes `SVC` are only for the grants and the devices:

| Code | Meaning |
|---|---|
| `SVC DENIED` | The user did not grant the service. |
| `SVC UNAVAILABLE` | The board has no such device, or the device is not attached. |
| `SVC BUSY` | Another program has the device. |

```tcl
try {
    set out [audio open out]
} trap {SVC DENIED} {msg} {
    status "This program needs the sound. Grant it in the settings."
} trap {SVC UNAVAILABLE} {msg} {
    status "No sound device"
}
```

TclOS writes an error that the program does not trap to the log, with the stack of the program, and sends it to the model as context for the next build.

[↑ Contents](#contents)

## WebAssembly

A program can have parts in WebAssembly for heavy compute. The interfaces of the services are WIT worlds. The model of each service makes the WIT and the Tcl commands, with the bindings generator of ztcl (witgen). Thus the two languages give the same calls, with the same handles and the same events.

[↑ Contents](#contents)

## Updates

A program updates with the same rule as the kernel ([Boot and updates](README.md#boot-and-updates)):

1. A new version runs on trial.
2. When it works, it becomes the version that starts. The old version stays.
3. When it fails at its first run, the last good version starts again, and the error goes to the model.

More rules:
- The grants carry over to the new version. A version that asks for a new service gets a new grant screen for that service only.
- A new kernel never changes what an existing command does: it only adds. A change that breaks a command gets a new version of the service in the manifest.

[↑ Contents](#contents)

## Rules for the model

1. Ask only for the services that the prompt needs.
2. Use the standard commands of Tcl and Tk where they exist.
3. Trap `SVC DENIED` and `SVC UNAVAILABLE`, and show a clear message on the screen. When a controller goes away, say so, and wait for `<<PadAttach>>`.
4. Save the work of the user only in standard formats.
5. Write Tcl. Use WebAssembly only for heavy compute.
6. Keep the first version small, and make it work. The user changes it with the next prompt.
7. Put the prompt and a short `README` with your decisions next to the program, so that the user can change them.

[↑ Contents](#contents)

## Example: a drum machine

Prompt: *"a drum machine I can play with a USB controller"*

```tcl
wm attributes . -fullscreen 1
wm title . "Drums"
set out [audio open out -rate 48000 -channels 2]
set pads {0 kick.wav 1 snare.wav 2 hat.wav 3 clap.wav}

bind . <<PadButton>> {
    if {"%s" eq "down" && [dict exists $pads %d]} {
        audio play $out [dict get $pads %d]
        flash %d
    }
}
bind . <<PadDetach>> {status "Plug the controller in again"}
```

[↑ Contents](#contents)

## Open questions

- **The grant screen.** The plan is one screen with all the services at the first run, and one screen for each new service of a later version.
- **The shared library.** The plan is typed folders (`audio/`, `images/`, `documents/`), so that the file dialogs filter by type with no index to keep.
- **The audio devices.** Which outputs does `audio out` give on each board: PWM, I2S, USB audio, or all three?
- **The names.** The names `audio`, `bt`, and the virtual events of the gamepad are not final. They follow the names of ztk when ztk has a command for the same thing.

[↑ Contents](#contents)

Copyright (c) 2026 Jeremy Collins
SPDX-License-Identifier: BSD-2-Clause
