# Module ztcl::device

`ztcl::device` gives the vibration, the haptics, the battery, and the network state of a phone.

```tcl
ztcl::device haptic success
set b [ztcl::device battery]
puts "[dict get $b level]% [dict get $b state]"
ztcl::device watch network -command {apply {{state} {
    puts "connected: [dict get $state connected]"
}}}
```

The command is not a package: it exists when the embedder turns on the capability `device`, and it is absent otherwise. A child interp has it only when its parent has it. The services come from the embedder (`Interp.device_host`): ztk fills them on Android and iOS. With no service, a subcommand gives the error `ZTCL DEVICE UNAVAILABLE`, as on a desktop.

`docs/dev/device-apis.md` of the repository is the design of the device APIs of iOS and Android: this module, [ztcl::location](location.md), [ztcl::motion](motion.md), and [ztcl::audio](audio.md).

## Commands

| Command | What it does |
|---|---|
| `ztcl::device battery` | The battery: `level` (0 to 100, or -1 with no level) and `state` (`charging`, `full`, `unplugged`, or `unknown`). iOS gives the level in steps of 5%. |
| `ztcl::device network` | The network: `connected` (1 or 0), `type` (`wifi`, `cellular`, `ethernet`, or `none`), `metered` (a network that costs), and `constrained` (Low Data Mode on iOS, Data Saver on Android). |
| `ztcl::device vibrate MS` | Vibrates for MS milliseconds, 0 to 10,000. |
| `ztcl::device vibrate -pattern LIST` | Vibrates with a pattern: on, off, on, and so on, 1 to 64 times of 0 to 10,000 milliseconds. On iOS a time or a pattern needs Core Haptics. |
| `ztcl::device haptic KIND` | A haptic feedback: `light`, `medium`, `heavy`, `success`, `warning`, or `error`. |
| `ztcl::device watch battery\|network -command SCRIPT` | Gives a handle, and runs SCRIPT with the dict of `battery` or `network` appended at each change, from the event loop. The first change comes soon after the call. |
| `ztcl::device cancel HANDLE` | Stops a watch. A handle that ended is no error. |

A watch needs the event loop: a script with no `vwait` and no Tk never sees its readings, as with `after`. While a watch is active, the event loop wakes at least every 20 milliseconds, since the host gives the readings from its own thread. The interpreter stops each watch when it ends.

## Try it

The examples of this section run with `--fake-device` of the `ztcl` program, a fixed host that gives the same answers in each run (`src/device_fake.zig`), so the doc tests run them. On a phone, the same script gets the answers of the device.

Read the battery and the network, then watch the battery until it is charged to 82 %:

<!-- run: --allow device,event --fake-device -->
```tcl
puts [ztcl::device battery]
puts [ztcl::device network]
set h [ztcl::device watch battery -command {apply {{d} {
    puts "battery: [dict get $d level] %"
    if {[dict get $d level] >= 82} { set ::done 1 }
}}}]
vwait ::done
ztcl::device cancel $h
```

```text
level 80 state charging
connected 1 type wifi metered 0 constrained 0
battery: 80 %
battery: 81 %
battery: 82 %
```

## The host

An embedder gives `Interp.device_host`, a table of functions: `battery`, `network`, `vibrate`, `haptic`, `watch`, and `stop`. Each one can be null, and gives false or null when the device cannot do it now. `watch` gets a `Sink` and a handle; the host calls `Sink.post` with each reading, from any thread.
