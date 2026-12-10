# Module `ztcl::device`

`ztcl::device` gives the battery and the network state of a phone, makes it vibrate or give a haptic feedback, and finds the services of the local network with DNS-SD (Bonjour).

<!-- run: --allow device,event --fake-device -->
```tcl
puts [ztcl::device battery]
puts [ztcl::device network]
set h [ztcl::device watch battery -command {apply {{d} {
    puts "now [dict get $d level] %"
    if {[dict get $d level] >= 82} { set ::done 1 }
}}}]
vwait ::done
ztcl::device cancel $h
```

```text
level 80 state charging
connected 1 type wifi metered 0 constrained 0
now 80 %
now 81 %
now 82 %
```

This example runs with `ztcl --allow device,event --fake-device`: the fake host of the `ztcl` program gives a phone on Wi-Fi whose battery charges from 80 %. On a phone, the same script gets the battery and the network of the phone.

## How a reading arrives

`ztcl::device battery` and `ztcl::device network` give the state now, at once, with no event loop. `ztcl::device watch battery|network -command SCRIPT` gives a handle such as `device1` at once, with no reading; the phone then sends the state at the start and at each change, from a thread of the OS, to the event loop of the interpreter. For each one the event loop runs SCRIPT with one more argument, the state as the dict of `battery` or `network`, so SCRIPT is a command prefix that takes one argument, such as `apply {{d} {...}}` or the name of a proc.

So no change arrives while the event loop does not run: a script needs `vwait`, `update`, or the event loop of Tk. A watch runs until `ztcl::device cancel HANDLE`, or until the interpreter ends.

## The readings

| Reading | Type | Meaning |
|---|---|---|
| `battery` `level` | integer, % | The charge, 0 to 100, or -1 when the device gives no level. iOS gives it in steps of 5 %. |
| `battery` `state` | word | `charging`, `full` (plugged in and full), `unplugged`, or `unknown`. |
| `network` `connected` | 0 or 1 | 1 when the device has a network that reaches the internet. |
| `network` `type` | word | `wifi`, `cellular`, `ethernet`, or `none`. |
| `network` `metered` | 0 or 1 | 1 for a network that costs, such as cellular or a hotspot. |
| `network` `constrained` | 0 or 1 | 1 in Low Data Mode (iOS) or with Data Saver (Android): the app should use less data. |

`vibrate` and `haptic` give no reading: they act and give an empty string.

## When there is no reading

| Case | What the script gets |
|---|---|
| The capability `device` is off | The command does not exist: `invalid command name "ztcl::device"`, with the errorCode `TCL LOOKUP COMMAND ztcl::device`. |
| The host has no such service (the `ztcl` program on a desktop, or no battery on a Mac) | The error `the battery is not available on this platform` (or `the network state`, `vibration`, `haptics`), with the errorCode `ZTCL DEVICE UNAVAILABLE`. A `watch` gives the same error. |
| A device with no motor, such as an iPad, or the iOS Simulator | `vibrate` gives `ZTCL DEVICE UNAVAILABLE`. |
| The permission of the user | None is asked. On Android, the manifest needs `VIBRATE` and `ACCESS_NETWORK_STATE`, which `ztk bundle` writes for the capability `device`, and Android grants them at the install. |

## The rate and the battery

A watch sends the state at the start and at each change, not on a timer of the script. On Android the host reads the battery and the network every 2 seconds and sends a change; iOS sends its own notifications. A watch costs little, but cancel it when the app does not need it.

## Platforms

| Platform | battery | network | vibrate | haptic |
|---|---|---|---|---|
| iOS (ztk) | UIDevice | `nw_path_monitor` | Core Haptics | UIKit feedback |
| Android (ztk) | BatteryManager | ConnectivityManager | Vibrator | the effects of Vibrator |
| macOS (ztk) | none | `nw_path_monitor` | none | none |
| The `ztcl` program, Linux, Windows | none | none | none | none |
| The web | none | none | none | none |

The `ztcl` program has no device; `--fake-device` gives it the fake host of the examples (`src/device_fake.zig`).

## Services of the local network

`ztcl::device services browse` finds the services of one type, such as the servers of an app on the local network, and `resolve` gives the host and the port of one. Then `socket` connects to it.

<!-- run: --allow device,event --fake-device --services-allow _stemstudio._tcp -->
```tcl
set h [ztcl::device services browse _stemstudio._tcp -command {apply {{d} {
    if {[dict exists $d found]} { lappend ::found [dict get $d found] }
}}}]
update
ztcl::device cancel $h
puts $::found
ztcl::device services resolve [lindex $::found 0] _stemstudio._tcp -command {set ::where}
vwait ::where
puts "[dict get $::where host] [dict get $::where port] [dict get $::where txt]"
```

```text
{Studio A} {Studio B}
studio-a.local. 8080 path /songs
```

The embedder lists the types that a script may browse: `--services-allow T,T` of the `ztcl` program. With no list, each type is an error, also with the capability `device`.

| Platform | DNS-SD |
|---|---|
| macOS, the `ztcl` program and ztk | `dns_sd` of the system |
| iOS (ztk) | `dns_sd` of the system. The Info.plist needs `NSLocalNetworkUsageDescription` and each type in `NSBonjourServices`. |
| Linux | none yet. The plan: Avahi over D-Bus (`org.freedesktop.Avahi.ServiceBrowser`). |
| Windows | none yet. The plan: `DnsServiceBrowse` and `DnsServiceResolve` of `dnsapi.dll` (Windows 10 and later). |
| Android (ztk) | none yet. The plan: `NsdManager.discoverServices` and `resolveService`, through JNI. |
| The web | none: a browser has no DNS-SD. |

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::device)

| Command | Description |
|---|---|
| [`ztcl::device battery`](https://beetlebug.org/ztcl/reference/ztcl-device/battery/) | Gives the level and the state of the battery. |
| [`ztcl::device network`](https://beetlebug.org/ztcl/reference/ztcl-device/network/) | Gives the state of the network. |
| [`ztcl::device vibrate MS` or `ztcl::device vibrate -pattern LIST`](https://beetlebug.org/ztcl/reference/ztcl-device/vibrate/) | Vibrates the device. |
| [`ztcl::device haptic KIND`](https://beetlebug.org/ztcl/reference/ztcl-device/haptic/) | Gives a haptic feedback. |
| [`ztcl::device watch battery\|network -command SCRIPT`](https://beetlebug.org/ztcl/reference/ztcl-device/watch/) | Runs a script at each change of the battery or the network. |
| [`ztcl::device services browse TYPE ?-domain DOMAIN? -command SCRIPT` or `ztcl::device services resolve NAME TYPE ?-domain DOMAIN? -command SCRIPT`](https://beetlebug.org/ztcl/reference/ztcl-device/services/) | Finds the services of the local network with DNS-SD (Bonjour), and gives the host and the port of one. |
| [`ztcl::device cancel HANDLE`](https://beetlebug.org/ztcl/reference/ztcl-device/cancel/) | Stops a watch, a browse, or a resolve. |

[//]: # (end commands)

## The capability

The command is not a package: it exists when the embedder turns on the capability `device`, and it is absent otherwise. A child interp has it only when its parent has it. While a watch is active, the event loop wakes at least every 20 milliseconds, since the host gives the readings from its own thread. The interpreter stops each watch when it ends.

`docs/dev/device-apis.md` of the repository is the design of the device APIs of iOS and Android: this module, [`ztcl::location`](location.md), [`ztcl::motion`](motion.md), and [`ztcl::audio`](audio.md). A WebAssembly module gets them through the import families of [the device APIs for WebAssembly](wasm-device.md).

## The host

An embedder gives `Interp.device_host`, a table of functions: `battery`, `network`, `vibrate`, `haptic`, `watch`, `stop`, and `services_browse`, `services_resolve`, and `services_stop` for DNS-SD. `services_browse` and `services_resolve` get a `services.Queue` and a handle; the host calls `found`, `lost`, `resolved`, or `failed` of the queue from any thread. `dnssd_darwin.fill` puts the DNS-SD of macOS and iOS in a table. `Interp.services_allow` is the list of the types that a script may use. Each one can be null, and gives false or null when the device cannot do it now. `watch` gets a `Sink` and a handle; the host calls `Sink.post` with each reading, from any thread.
