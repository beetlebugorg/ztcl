# Module ztcl::motion

`ztcl::motion` gives the readings of the motion sensors of a phone: the accelerometer, the gyroscope, the rotation, and the heading.

```tcl
if {[ztcl::motion has accelerometer]} {
    ztcl::motion watch accelerometer -interval 50 -command {apply {{d} {
        # Tilt a ball: x and y of gravity in m/s².
        move_ball [dict get $d x] [dict get $d y]
    }}}
}
```

The command is not a package: it exists when the embedder turns on the capability `sensors`, and it is absent otherwise. A child interp has it only when its parent has it. The services come from the embedder (`Interp.device_host`): ztk fills them on iOS and Android. With no service, `has` gives 0 and `watch` gives the error `ZTCL MOTION UNAVAILABLE`, as the `ztcl` program on a desktop. The sensors need no permission of the user on iOS or Android.

## Commands

| Command | What it does |
|---|---|
| `ztcl::motion has KIND` | 1 when the device has the sensor KIND: `accelerometer`, `gyroscope`, `rotation`, or `heading`. |
| `ztcl::motion watch KIND ?-interval MS? -command SCRIPT` | Gives a handle such as `motion1`, and runs SCRIPT with a reading about each MS milliseconds, 10 to 60,000, and 100 by default. |
| `ztcl::motion cancel HANDLE` | Stops a watch. A handle that ended is no error. |

## The readings

The values have the same units and axes on iOS and Android, in the axes of the device in portrait. Each reading has `time` in milliseconds of the uptime of the device.

| Sensor | Keys |
|---|---|
| `accelerometer` | `x y z` in m/s², with gravity: +9.81 on z with the phone flat and face up. |
| `gyroscope` | `x y z` in rad/s. |
| `rotation` | A quaternion `x y z w` in the frame east, north, up, as the rotation vector of Android. |
| `heading` | `magnetic` and `accuracy` in degrees, and `true` in degrees while a location is known. |

The scripts run from the event loop: a script with no `vwait` and no Tk never sees them. While a watch is active, the event loop wakes at least every 20 milliseconds, since the host gives the readings from its own thread.

## Try it

The examples of this section run with `--fake-device` of the `ztcl` program, a fixed host that gives the same answers in each run (`src/device_fake.zig`), so the doc tests run them. On a phone, the same script gets the answers of the device.

Ask which sensors the device has, then read the heading three times:

<!-- run: --allow sensors,event --fake-device -->
```tcl
foreach k {accelerometer gyroscope rotation heading} {
    puts "$k [ztcl::motion has $k]"
}
set n 0
set h [ztcl::motion watch heading -interval 100 -command {apply {{d} {
    puts "heading [dict get $d magnetic]° at [dict get $d time] ms"
    if {[incr ::n] == 3} { set ::done 1 }
}}}]
vwait ::done
ztcl::motion cancel $h
```

```text
accelerometer 1
gyroscope 1
rotation 1
heading 1
heading 0.0° at 1000 ms
heading 30.0° at 1100 ms
heading 60.0° at 1200 ms
```

## The host

An embedder fills `motion_has` and `motion` of `Interp.device_host`, the table of [ztcl::device](device.md). `motion` gets a `Sink`, a handle, the sensor, and the interval, and the host posts each reading with `Sink.post`, from any thread, converted to the units above. `stop` ends the watch.
