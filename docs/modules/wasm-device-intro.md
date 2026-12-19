# The device APIs for WebAssembly

A WebAssembly module of [`ztcl::wasm`](wasm.md) gets the APIs of a phone that a Tcl script has: the battery, the network, vibration, and haptics ([`ztcl::device`](device.md)), the position ([`ztcl::location`](location.md)), the motion sensors ([`ztcl::motion`](motion.md)), and sounds ([`ztcl::audio`](audio.md)). A program in Rust, Zig, C, or another language that compiles to wasm calls them as imports.

Use these imports for a module that does the work of an app on a phone, such as a map, a game with tilt, or a tracker of walks. The Tcl commands give the same answers, so a script and a module can share the work.

The package is `ztcl:device@0.1.0` in [wit/device/](../../wit/device/info.wit), with four interfaces. Each interface is an import family of [`ztcl::wasm::host`](wasm-host.md), with the common rules of its error codes, handles, and byte ranges.

| Family | Tcl command | Capability | Permission of the user |
|---|---|---|---|
| `info` | `ztcl::device` | `device` | none (Android: `VIBRATE` and `ACCESS_NETWORK_STATE` in the manifest, which Android grants at the install) |
| `location` | `ztcl::location` | `location` | a dialog of the OS: iOS needs `NSLocationWhenInUseUsageDescription` in its Info.plist; Android the fine and coarse location in its manifest |
| `motion` | `ztcl::motion` | `sensors` | none |
| `audio` | `ztcl::audio` | `audio` | none |

A capability lets a script ask; the OS asks the user. With no permission, a module gets no position: its handle gets the failure `denied`.

## The grant

A module gets a family only when the host script gives it with `-grant`, and only when the interpreter has the capability of the family:

```tcl
package require ztcl::wasm::host
proc log {ptr len} { puts [ztcl::wasm memory $::w string $ptr $len] }
set w [ztcl::wasm::host instantiate [ztcl::wasm load app.wasm] \
    -grant {location {} motion {-handles 4}} -imports {tk {log log}}]
ztcl::wasm call $w app_init
vwait done
```

Each family has the option `-handles N`, the most handles that are live at once (16 by default), and `audio` has `-max-bytes N`, the most bytes of one sound (16 MiB by default). The import `tk.log` of these examples is a proc of the host script that prints the text of the module. An app of ztk gives the same import, so the same module runs in a ztk app on iOS and Android, where the line goes to the log of the app.

## How a reading arrives

A function that watches, such as `location.watch` or `motion.watch`, takes a callback: a number that the module chooses. It gives a handle at once, with no reading. The sensor or the service of the phone then sends each reading, from a thread of the OS, to the event loop of the host script, and for each one the host calls the export `app_event(callback)` of the module. In that call, and only there, `event_f64(key)` gives a number of the reading and `event_str(key, buf)` its text.

So no reading arrives while the event loop of the host does not run: the host script needs `vwait`, or the event loop of Tk in an app of ztk, after `app_init`. A function that gives a state at once, such as `info.battery_level` or `motion.has`, needs no event. A callback of 0 gets no event.

The keys of a reading are those of the dict of the Tcl command, with the same units:

| Family | The keys of a reading | Where they are |
|---|---|---|
| `info` | `level`, `state` of the battery; `connected`, `type`, `metered`, `constrained` of the network | [`ztcl::device`](device.md#the-readings) |
| `location` | `latitude`, `longitude`, `accuracy`, `altitude`, `vaccuracy`, `speed`, `course`, `time`; `permission` of `request`; `error` of a failure | [`ztcl::location`](location.md#the-readings) |
| `motion` | `x`, `y`, `z` (and `w` of `rotation`); `magnetic`, `accuracy`, `true` of `heading`; `time` | [`ztcl::motion`](motion.md#the-readings) |
| `audio` | `status`: `done`, `stopped`, or `error` | [`ztcl::audio`](audio.md#the-end) |

`event_f64` gives NaN for a key with no number, such as `latitude` in a failure, which has the key `error` in its place; `event_str` gives the text of any key, such as `state` or `error`.

A handle of `request`, `get`, or `play` ends at its event, and a handle of a watch ends at a failure or at `cancel`. The module needs an export `app_event` for a callback that is not 0: else the function gives `state`. An embedder that calls the module from its own loop, such as ztk, sets `::ztcl::wasm::host::device::deliver` to a command prefix that gets each event and calls `::ztcl::wasm::host::device::Deliver` when the module can take it.

## Examples

Each example is the same module in C, Zig, Go, and Rust, in [examples/wasm/device/](../../examples/wasm/device/). The top of each source has the command that builds it:

| Language | Build |
|---|---|
| C | `zig cc -target wasm32-wasi -mexec-model=reactor -O2 main.c -o c.wasm` |
| Zig | `zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=zig.wasm` |
| Go | `GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o go.wasm main.go` |
| Rust | `cargo build --release --target wasm32-unknown-unknown`, a crate with `crate-type = ["cdylib"]` and no dependency |

The C and Go modules use WASI for their runtime, so the host script gives `-wasi {}`, with no folder; the runtime of Go also reads the clock, so its run needs the capability `clock`. The tab Tcl is the host script of the example: it takes the language as its argument.

The output of each example is that of `ztcl --allow package,file,channels,event,CAPABILITY --fake-device host.tcl LANG`, with a host script like that of [the grant](#the-grant) and the family of the example. The fake host of `--fake-device` gives the same answers in each run.

### The battery

<!-- example battery -->

```text
now 80 %
changed to 80 %
changed to 81 %
changed to 82 %
```

### The position

<!-- example position -->

```text
at 42.3314, -83.0458, within 5 m
```

### The motion sensors

<!-- example motion -->

```text
heading 0°
heading 30°
heading 60°
```

### A sound

<!-- example sound -->

```text
the sound ended: done
```

On a desktop, with no fake host, each family gives `unavailable`: a module can test that at its start, as the battery example does with its level.
