# Device APIs: one surface for iOS and Android

This is the design of the APIs of a phone that are not GUI: location, motion, audio out, vibration, battery, and network state. It is for review by the sessions of Android (Windows) and iOS (macOS) before any code. The owner's rules: a capability for each feature, off by default; no data without the user's permission of the OS; events through the event loop; one Tcl surface where the platforms agree.

## 1. One namespace for each feature

A script for a phone runs on iOS and on Android, so the commands do not name the platform. Each feature is one ensemble, with the same subcommands, options, and results on both:

| Command | Feature | Capability |
|---|---|---|
| `ztcl::location` | the position of the device | `location` |
| `ztcl::motion` | accelerometer, gyroscope, rotation | `sensors` |
| `ztcl::audio` | play a sound, volume | `audio` |
| `ztcl::device` | vibration, battery, network state | `device` |

`ztcl::android` and `ztcl::ios` keep only what one platform has: for example the step counter of Android, or the heading of CoreLocation if Android does not get it. A desktop host or a host with no device service registers no command, or gives the error `location is not available on this platform` when the embedder turns the capability on with no service.

## 2. Capabilities and permissions

- Four new capabilities: `location`, `sensors`, `audio`, and `device`. Each is off in the default interpreter, the library, and wasm (rule 3 of AGENTS.md). A test proves that each is absent by default. A child interpreter or a thread gets one only from a parent that has it.
- A project lists them in `allow`. `ztk bundle` then writes the permissions of the OS for each one, and only for those:

| Capability | Android manifest | iOS Info.plist |
|---|---|---|
| `location` | `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` | `NSLocationWhenInUseUsageDescription` (text from the key `usage` of the project) |
| `sensors` | none | `NSMotionUsageDescription` |
| `audio` | none | none |
| `device` | `VIBRATE`, `ACCESS_NETWORK_STATE` | none |

- A capability lets a script ask. The OS asks the user. With no permission of the user, a command gives no data: the callback gets the status `denied`, and `status` says so. No location in the background in this design: a watch stops when the app leaves the foreground, and starts again when it comes back.

## 3. Events

Each command that waits for the OS has the option `-command SCRIPT` and gives a handle at once. The host sends each reading to the event loop of the interpreter, and the loop runs the script with one dict appended. `cancel HANDLE` stops it; a handle that ended is no error. A script with no event loop (no `vwait`, no Tk) never sees a callback, as with `after`.

## 4. The commands

```text
ztcl::location status
    -> dict: permission granted|denied|undetermined, enabled 0|1
ztcl::location request -command SCRIPT
    -> handle; SCRIPT gets {permission granted|denied}
ztcl::location get ?-accuracy best|balanced|low? ?-timeout MS? -command SCRIPT
    -> handle; SCRIPT gets one reading or {error timeout|denied|unavailable}
ztcl::location watch ?-accuracy ...? ?-distance METERS? ?-interval MS? -command SCRIPT
    -> handle; SCRIPT gets each reading
ztcl::location cancel HANDLE

ztcl::motion has accelerometer|gyroscope|rotation   -> 1 or 0
ztcl::motion watch KIND ?-interval MS? -command SCRIPT  -> handle
ztcl::motion cancel HANDLE

ztcl::audio play FILE|-data BYTES ?-volume 0.0-1.0? ?-loop COUNT? ?-command SCRIPT?
    -> handle; SCRIPT runs at the end with {status done|stopped|error}
ztcl::audio stop HANDLE
ztcl::audio volume HANDLE ?VALUE?

ztcl::device vibrate MS ?-pattern {ON OFF ON ...}?
ztcl::device battery   -> dict: level 0-100 or -1, state charging|full|unplugged|unknown
ztcl::device network   -> dict: connected 0|1, type wifi|cellular|ethernet|none, metered 0|1
ztcl::device watch battery|network -command SCRIPT  -> handle
ztcl::device cancel HANDLE
```

The `-command` scripts are prefixes: the dict goes at the end, as with `fileevent`.

## 5. Units and keys

The same on both platforms, converted by the host:

- A location: `latitude`, `longitude` (degrees), `altitude` (meters, or absent), `accuracy` (meters, the radius), `speed` (m/s, or absent), `course` (degrees from north, or absent), `time` (milliseconds of the epoch).
- `accelerometer`: `x y z` in m/s², with gravity, in the axes of the device in portrait. iOS gives g: the host multiplies by 9.80665.
- `gyroscope`: `x y z` in rad/s. `rotation`: a quaternion `x y z w`.
- Each motion reading has `time` in milliseconds of the uptime of the device.
- `-accuracy best` is the GPS; `balanced` is about 100 m (network); `low` is about 3 km (iOS `kCLLocationAccuracyThreeKilometers`, Android `PRIORITY_LOW_POWER`).

## 6. Where the code lives

ztcl has no JNI and no Objective-C. It defines a host interface, `Host.device`, a table of functions that the embedder fills, as with `Host.clock` and `Host.local`: `locate`, `watch`, `cancel`, `motion`, `play`, `stop`, `vibrate`, `battery`, `network`. Each sends its result to the event host of the interpreter. ztcl owns the Tcl commands, the options, the checks, the handles, and the dicts.

- Android: ztk's platform (`src/platform/android/`) fills the table with JNI calls to `LocationManager`, and the NDK for the rest: `ASensorManager` for motion, AAudio for audio, plus JNI for `Vibrator`, `BatteryManager`, and `ConnectivityManager`.
- iOS: ztk's platform fills it with CoreLocation, CoreMotion, AVAudioPlayer, and UIDevice, through the Objective-C runtime.
- An app of libztcl gives its own table, or none.

## 7. Tests and stages

- A fake host in the unit tests gives fixed readings, so the tests stay offline and deterministic, as the fake clock does.
- Each platform runs one test script on its emulator or simulator with fake locations (`adb emu geo fix`, `simctl location`).
- Stages: (1) this design, agreed; (2) the capabilities, `Host.device`, and `ztcl::device`; (3) `ztcl::location`; (4) `ztcl::motion`; (5) `ztcl::audio`; (6) the permissions of `ztk bundle`. One small PR for each, Android and iOS in parallel.

## 8. Questions for the iOS session

1. Is `ztcl::location request` needed, or does the first `get` or `watch` ask?
2. CoreLocation has a heading (compass). Is it in `ztcl::location` (`watch -heading`) or only in `ztcl::ios`?
3. Does iOS need `ztcl::audio` to set the audio session category (mix with other apps or not), and as an option of `play` or a command?
4. Are the keys of section 5 the ones you want for the dicts?
