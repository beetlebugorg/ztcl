# The command reference: ztcl::motion. The format is in
# docs/dev/reference-format.md.

command ztcl::motion {
    area ztcl
    since 1.0.0-beta.6
    capability sensors
    flags {--allow sensors}
    synopsis {ztcl::motion SUBCOMMAND ?ARG ...?}
    summary {Gives the readings of the motion sensors of a phone.}
    description {
        The accelerometer, the gyroscope, the rotation, and the heading of a phone. The command is not a package: it exists when the embedder turns on the capability `sensors`, and a child interp has it only when its parent has it.

        The services come from `Interp.hosts.device` of the embedder, which ztk fills on iOS and Android. A host with no service for a sensor, as the `ztcl` program on a desktop, gives the error `ZTCL MOTION UNAVAILABLE`.

        The examples of this page run with `--allow sensors` and no host.
    }
    returns {The result of the subcommand.}
    page modules/motion/
    see {ztcl::location ztcl::device}
    example {ztcl::motion has accelerometer} 0
    error {ztcl::motion} {wrong # args: should be "ztcl::motion subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::motion bogus} {unknown or ambiguous subcommand "bogus": must be cancel, has, or watch} {TCL LOOKUP SUBCOMMAND}

    subcommand has {
        synopsis {ztcl::motion has accelerometer|gyroscope|rotation|heading}
        summary {Tells whether the device has a sensor.}
        description {Gives 1 when the host can watch the sensor, and 0 otherwise.}
        returns {1 or 0.}
        see {{ztcl::motion watch}}
        example {ztcl::motion has heading} 0 -note {A host with no sensors, as a desktop.}
        error {ztcl::motion has compass} {bad sensor "compass": must be accelerometer, gyroscope, rotation, or heading} NONE
    }

    subcommand watch {
        synopsis {ztcl::motion watch accelerometer|gyroscope|rotation|heading ?-interval MS? -command SCRIPT}
        summary {Runs a script at each reading of a sensor.}
        description {
            Gives a handle, and runs SCRIPT with the dict of each reading appended, from the event loop, about each MS milliseconds: 10 to 60,000, and 100 by default. Each dict has `time`, in milliseconds of the uptime of the device.

            The axes are those of the device in portrait. `accelerometer` gives `x y z` in m/s² with gravity: +9.81 on z with the phone flat and face up. `gyroscope` gives `x y z` in rad/s. `rotation` gives a quaternion `x y z w` in the frame east, north, up. `heading` gives `magnetic` and `accuracy` in degrees, and `true` in degrees while a location is known.

            While a watch is active, the event loop wakes at least every 20 milliseconds, since the host gives the readings from its own thread. The interpreter stops each watch when it ends.
        }
        returns {A handle, such as `motion1`.}
        see {{ztcl::motion cancel} vwait}
        example {catch {ztcl::motion watch gyroscope -command puts} msg; set msg} {the gyroscope is not available on this platform}
        error {ztcl::motion watch gyroscope -command puts} {the gyroscope is not available on this platform} {ZTCL MOTION UNAVAILABLE}
        error {ztcl::motion watch gyroscope -interval 5 -command puts} {bad interval "5": must be 10 to 60000 milliseconds} {ZTCL MOTION VALUE}
        error {ztcl::motion watch gyroscope} {wrong # args: should be "ztcl::motion watch accelerometer|gyroscope|rotation|heading ?-interval ms? -command script"} {TCL WRONGARGS}
        option -interval {
            type {integer}
            summary {Sets the time in milliseconds between two readings, from 10 to 60,000.}
        }
    }

    subcommand cancel {
        synopsis {ztcl::motion cancel HANDLE}
        summary {Stops a watch.}
        description {Stops the watch of HANDLE: its script runs no more. A handle that ended is no error.}
        returns {An empty string.}
        see {{ztcl::motion watch}}
        example {ztcl::motion cancel motion7} {}
        error {ztcl::motion cancel x1} {bad handle "x1"} {ZTCL MOTION HANDLE}
    }
}
