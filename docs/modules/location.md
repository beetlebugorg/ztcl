# Module ztcl::location

`ztcl::location` gives the position of a phone.

```tcl
ztcl::location get -accuracy balanced -timeout 10000 -command {apply {{d} {
    if {[dict exists $d error]} {
        puts "no position: [dict get $d error]"
    } else {
        puts "[dict get $d latitude] [dict get $d longitude], ±[dict get $d accuracy] m"
    }
}}}
```

The command is not a package: it exists when the embedder turns on the capability `location`, and it is absent otherwise. A child interp has it only when its parent has it. The services come from the embedder (`Interp.device_host`): ztk fills them on iOS and macOS with CoreLocation, and on Android with the LocationManager. With no service, a subcommand gives the error `ZTCL LOCATION UNAVAILABLE`, as the `ztcl` program on a desktop.

A capability lets a script ask; the OS asks the user. With no permission, the command gives no position: the script gets `{error denied}`, and `status` says so. An app of ztk for iOS needs a text for the dialog in its Info.plist (`NSLocationWhenInUseUsageDescription`). On Android, `ztk bundle` writes the permissions of the fine and the coarse location for the capability `location`.

## Commands

| Command | What it does |
|---|---|
| `ztcl::location status` | `permission` (`granted`, `denied`, or `undetermined`) and `enabled` (1 when the location service of the device is on). It shows no dialog. |
| `ztcl::location request -command SCRIPT` | Shows the dialog of the OS when the permission is undetermined, and runs SCRIPT one time with `{permission granted}` or `{permission denied}`. |
| `ztcl::location get ?-accuracy A? ?-timeout MS? -command SCRIPT` | Runs SCRIPT one time with a position, or with `{error denied}`, `{error unavailable}`, or `{error timeout}`. |
| `ztcl::location watch ?-accuracy A? ?-distance M? ?-interval MS? -command SCRIPT` | Runs SCRIPT at each new position. An error ends it. |
| `ztcl::location cancel HANDLE` | Stops a handle. A handle that ended is no error. |

`request`, `get`, and `watch` give a handle such as `location1`. `get` and `watch` also ask for the permission when it is undetermined, so a short script works; `request` picks the moment of the dialog.

A position is a dict: `latitude` and `longitude` in degrees, `altitude` and `vaccuracy` in meters when the device has them, `accuracy` (the radius in meters), `speed` in m/s and `course` in degrees from north when the device has them, and `time` in milliseconds of the epoch. `-accuracy best` is the GPS, `balanced` about 100 meters, and `low` about 3 kilometers.

The scripts run from the event loop: a script with no `vwait` and no Tk never sees them, as with `after`. While a handle is active, the event loop wakes at least every 20 milliseconds, since the host gives the positions from its own thread. The interpreter stops each handle when it ends.

## Try it

The examples of this section run with `--fake-device` of the `ztcl` program, a fixed host that gives the same answers in each run (`src/device_fake.zig`), so the doc tests run them. On a phone, the same script gets the answers of the device.

Ask for the permission, then get one position:

<!-- run: --allow location,event --fake-device -->
```tcl
puts [ztcl::location status]
ztcl::location request -command {apply {{d} {
    puts "permission: [dict get $d permission]"
    ztcl::location get -accuracy best -command {apply {{d} {
        set lat [dict get $d latitude]
        set lon [dict get $d longitude]
        puts "at $lat $lon, ±[dict get $d accuracy] m"
        set ::done 1
    }}}
}}}
vwait ::done
```

```text
permission granted enabled 1
permission: granted
at 42.3314 -83.0458, ±5.0 m
```

Follow the position as the phone moves. An error, such as `{error denied}`, ends a watch:

<!-- run: --allow location,event --fake-device -->
```tcl
set n 0
set h [ztcl::location watch -distance 10 -command {apply {{d} {
    if {[dict exists $d error]} {
        puts "error: [dict get $d error]"
        set ::done 1
        return
    }
    puts [format "%.4f, %.1f m/s" [dict get $d latitude] [dict get $d speed]]
    if {[incr ::n] == 3} { set ::done 1 }
}}}]
vwait ::done
ztcl::location cancel $h
```

```text
42.3314, 0.0 m/s
42.3315, 11.1 m/s
42.3316, 11.1 m/s
```

## The host

An embedder fills `location_status` and `locate` of `Interp.device_host`, the table of [ztcl::device](device.md). `locate` gets a `Sink`, a handle, and what to start: `request`, `get`, or `watch`, with the accuracy, the distance, and the interval. The host posts a `location`, a `permission`, or a `failure` with `Sink.post`, from any thread, and `stop` ends the handle. ztcl ends a handle of `get` at its first position, a handle of `request` at its answer, and each handle at a failure or at the deadline of `-timeout`.
