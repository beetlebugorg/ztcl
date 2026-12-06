# Device APIs: one surface for iOS and Android

This is the design of the APIs of a phone that are not GUI: location, motion, audio out, vibration, battery, and network state. The sessions of Android (Windows) and iOS (macOS) agreed on it before code; section 9 has the review. The owner's rules: a capability for each feature, off by default; no data without the user's permission of the OS; events through the event loop; one Tcl surface where the platforms agree; and the same APIs in WIT for a WebAssembly guest.

## 1. One namespace for each feature

A script for a phone runs on iOS and on Android, so the commands do not name the platform:

| Command | Feature | Capability |
|---|---|---|
| `ztcl::location` | the position of the device | `location` |
| `ztcl::motion` | accelerometer, gyroscope, rotation, heading | `sensors` |
| `ztcl::audio` | play a sound, volume, the audio session | `audio` |
| `ztcl::device` | vibration, haptics, battery, network state | `device` |

`ztcl::android` and `ztcl::ios` keep only what one platform has, such as the step counter. macOS has CoreLocation, AVAudioPlayer, IOKit battery, and `nw_path_monitor`, so its host serves `location`, `audio`, and `device` with the code of iOS; it has no `motion`. A host with no service for a feature gives the error `unavailable`.

## 2. Capabilities and permissions

- Four new capabilities: `location`, `sensors`, `audio`, and `device`. Each is off in the default interpreter, the library, and wasm (rule 3 of AGENTS.md), and a test proves each absent by default. A child interpreter or a thread gets one only from a parent that has it.
- A project lists them in `allow`. `ztk bundle` writes the permissions of the OS only for those:

| Capability | Android manifest | iOS Info.plist |
|---|---|---|
| `location` | `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` | `NSLocationWhenInUseUsageDescription`, from the key `usage` |
| `sensors` | none | none: raw motion and attitude need no permission on iOS |
| `audio` | none | none |
| `device` | `VIBRATE`, `ACCESS_NETWORK_STATE` | none |

- `ztk bundle` stops when a project allows `location` and has no text in `usage`, since App Store review rejects an empty one.
- A capability lets a script ask; the OS asks the user. With no permission, a command gives no data: the callback gets `{error denied}`, and `status` says so. No location in the background: a watch stops when the app leaves the foreground and starts again when it comes back.

## 3. Events

Each command that waits for the OS has the option `-command SCRIPT` and gives a handle at once. The host posts each reading to the event loop of the interpreter, and the loop runs SCRIPT with one dict appended, as with `fileevent`. `cancel HANDLE` stops it; a handle that ended is no error. A script with no event loop never sees a callback, as with `after`.

CoreLocation calls its delegate on the run loop of the thread that made the manager. In ztk that is the main run loop. A plain `ztcl` on macOS has none, so its host runs CoreLocation on its own thread with a CFRunLoop and posts each reading to the event loop.

## 4. The commands

```text
ztcl::location status            -> {permission granted|denied|undetermined enabled 0|1}
ztcl::location request -command SCRIPT                   -> handle; {permission granted|denied}
ztcl::location get ?-accuracy best|balanced|low? ?-timeout MS? -command SCRIPT
ztcl::location watch ?-accuracy ..? ?-distance M? ?-interval MS? -command SCRIPT
ztcl::location cancel HANDLE

ztcl::motion has accelerometer|gyroscope|rotation|heading   -> 1 or 0
ztcl::motion watch KIND ?-interval MS? -command SCRIPT      -> handle
ztcl::motion cancel HANDLE

ztcl::audio session ?ambient|playback|solo?
ztcl::audio play FILE|-data BYTES ?-volume 0.0-1.0? ?-loop COUNT? ?-command SCRIPT?
ztcl::audio stop HANDLE
ztcl::audio volume HANDLE ?VALUE?

ztcl::device vibrate MS ?-pattern {ON OFF ON ...}?
ztcl::device haptic light|medium|heavy|success|warning|error
ztcl::device battery   -> {level 0-100|-1 state charging|full|unplugged|unknown}
ztcl::device network   -> {connected 0|1 type wifi|cellular|ethernet|none metered 0|1 constrained 0|1}
ztcl::device watch battery|network -command SCRIPT  -> handle
ztcl::device cancel HANDLE
```

- `request` picks the moment of the dialog of the OS. `get` and `watch` also ask when the state is `undetermined`, so a short script works too.
- `get` and `watch` give a reading, or `{error timeout|denied|unavailable}`. `play` ends with `{status done|stopped|error}`.
- `session`: `ambient` (the default) mixes with other apps and follows the silent switch; `playback` plays with the switch on; `solo` stops the audio of other apps (audio focus on Android).
- `vibrate` with a time or a pattern needs Core Haptics on iOS (iPhone 8 and later), and gives `unavailable` without it. `haptic` works on each phone.
- `battery` on iOS has steps of 5%, and the Simulator gives `-1` and `unknown`. `network` on iOS comes from `nw_path_monitor`: `metered` is `isExpensive`, and `constrained` is Low Data Mode (on Android, Data Saver).

## 5. Units and keys

The same on both platforms; each host converts:

- A location: `latitude`, `longitude` (degrees), `altitude` and `vaccuracy` (meters, or absent), `accuracy` (meters, the radius), `speed` (m/s, or absent), `course` (degrees from north, or absent), `time` (milliseconds of the epoch).
- `accelerometer`: `x y z` in m/s², with gravity, in the axes of the device in portrait: +9.81 on z with the phone flat and face up, as Android. iOS gives -1 g there, so its host multiplies by -9.80665.
- `gyroscope`: `x y z` in rad/s. `rotation`: a quaternion `x y z w` in the frame east, north, up, as the rotation vector of Android; iOS reads the frame `xMagneticNorthZVertical` and turns it by 90° about z.
- `heading`: `magnetic` and `accuracy` (degrees), and `true` (degrees) only while a location is known.
- Each motion reading has `time` in milliseconds of the uptime of the device.
- `-accuracy best` is the GPS, `balanced` about 100 m, and `low` about 3 km.

## 6. Where the code lives

ztcl has no JNI and no Objective-C. It defines `Host.device`, a table of functions that the embedder fills, as with `Host.clock`: `locate`, `watch`, `cancel`, `motion`, `session`, `play`, `stop`, `vibrate`, `haptic`, `battery`, `network`. Each posts its result to the event host of the interpreter. ztcl owns the commands, the options, the checks, the handles, and the dicts.

- Android: ztk's platform fills the table: JNI for `LocationManager`, `Vibrator`, `BatteryManager`, and `ConnectivityManager`; the NDK for `ASensorManager` and AAudio.
- iOS and macOS: ztk's platform and the `ztcl` program fill it with CoreLocation, CoreMotion, AVAudioPlayer, Core Haptics, IOKit or UIDevice, and `nw_path_monitor`.
- An app of libztcl gives its own table, or none.

## 7. The same APIs in WIT

A WebAssembly guest gets the same APIs as imports. The package is `ztcl:device@0.1.0`, in `wit/device/`, with four interfaces that mirror section 1: `location`, `motion`, `audio`, and `info` (battery, network, vibration, haptics). Each has the functions, the options as records, the units of section 5, and the errors of section 4 as an `error-code` enum (`denied`, `timeout`, `unavailable`, `handle`).

- The core form of each type is that of `wit/host/vm.wit`: an i32 result, a negative value an error, and `last-error` for its text.
- A guest gets an interface only when the host grants it (`ztcl::wasm::host instantiate -grant {location {...}}`, as `vm`), and only when its interpreter has the capability.
- Events use the mechanism of the apps of ztk (`tk.wit`, `native.wit`): the module chooses a callback number, the host calls its export `app_event` from the event loop, and the module reads the reading with `event-f64 KEY` and `event-str KEY`.

## 8. Tests and stages

- A fake host in the unit tests gives fixed readings, so the tests stay offline and deterministic, as the fake clock does. Each platform runs one test script on its emulator or simulator with fake locations (`adb emu geo fix`, `simctl location`).
- Stages, one small PR each: (1) the Tcl surface, the capabilities, and `Host.device` with the fake host; (2) the backends of Android and iOS for `ztcl::device`, `location`, `motion`, and `audio`, in parallel; (3) the permissions of `ztk bundle`; (4) the WIT package and a Rust example.

## 9. Review

The iOS session reviewed the first draft. Its answers are in this text: keep `request`; heading is shared, under `sensors`; one `session` command; the keys with `vaccuracy`, the sign of the accelerometer, and the frame of `rotation`; no motion key in Info.plist; `usage` required for `location`; the run loop of CoreLocation; `haptic`; the steps of the battery and `constrained`; and the reuse on macOS.
