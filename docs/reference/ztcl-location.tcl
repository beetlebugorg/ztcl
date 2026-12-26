# The command reference: ztcl::location. The format is in
# docs/dev/reference-format.md.

command ztcl::location {
    area ztcl
    since 1.0.0-beta.6
    capability location
    flags {--allow location}
    synopsis {ztcl::location SUBCOMMAND ?ARG ...?}
    summary {Gives the position of a phone.}
    description {
        The position of a phone: the permission of the OS, one reading, or a reading at each move. The command is not a package: it exists when the embedder turns on the capability `location`, and a child interp has it only when its parent has it.

        The services come from `Interp.hosts.device` of the embedder, which ztk fills on iOS and macOS with CoreLocation, and on Android. A host with no location service, as the `ztcl` program on a desktop, gives the error `ZTCL LOCATION UNAVAILABLE`. With no permission of the user, the command gives no position: the script gets `{error denied}`.

        The examples of this page run with `--allow location` and no host, so each one is an error.
    }
    returns {The result of the subcommand.}
    page modules/location/
    see {ztcl::device}
    example {catch {ztcl::location status} msg opts; list $msg [dict get $opts -errorcode]} {{the location is not available on this platform} {ZTCL LOCATION UNAVAILABLE}}
    error {ztcl::location} {wrong # args: should be "ztcl::location subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::location bogus} {unknown or ambiguous subcommand "bogus": must be cancel, get, request, status, or watch} {TCL LOOKUP SUBCOMMAND}

    subcommand status {
        synopsis {ztcl::location status}
        summary {Gives the permission and whether the location service is on.}
        description {Gives a dict: `permission`, one of `granted`, `denied`, or `undetermined` (the user has not answered yet), and `enabled`, 1 when the location service of the device is on. It shows no dialog.}
        returns {A dict with the keys `permission` and `enabled`.}
        see {{ztcl::location request}}
        example {catch {ztcl::location status} msg; set msg} {the location is not available on this platform} -note {A host with no location service, as a desktop.}
        error {ztcl::location status x} {wrong # args: should be "ztcl::location status"} {TCL WRONGARGS}
    }

    subcommand request {
        synopsis {ztcl::location request -command SCRIPT}
        summary {Asks the user for the permission.}
        description {Gives a handle, and shows the dialog of the OS when the permission is undetermined. SCRIPT runs one time with `{permission granted}` or `{permission denied}` appended, from the event loop, and the handle ends. `get` and `watch` also ask when the permission is undetermined; `request` picks the moment of the dialog.}
        returns {A handle, such as `location1`.}
        see {{ztcl::location status}}
        example {catch {ztcl::location request -command puts} msg; set msg} {the location is not available on this platform}
        error {ztcl::location request} {wrong # args: should be "ztcl::location request -command script"} {TCL WRONGARGS}
        error {ztcl::location request -accuracy best -command puts} {bad option "-accuracy": must be -command} NONE
    }

    subcommand get {
        synopsis {ztcl::location get ?-accuracy best|balanced|low? ?-timeout MS? -command SCRIPT}
        summary {Gives one position.}
        description {
            Gives a handle, and runs SCRIPT one time with a dict appended, from the event loop: a position, or `{error denied}`, `{error unavailable}`, or `{error timeout}`. The handle then ends.

            A position has the keys `latitude` and `longitude` (degrees), `altitude` and `vaccuracy` (meters, when the device has them), `accuracy` (the radius in meters), `speed` (m/s) and `course` (degrees from north) when the device has them, and `time` (milliseconds of the epoch).

            `-accuracy best` is the GPS, `balanced` about 100 meters, and `low` about 3 kilometers; the default is `best`. `-timeout MS` gives `{error timeout}` when no position came in MS milliseconds, 0 to 3,600,000.
        }
        returns {A handle, such as `location1`.}
        see {{ztcl::location watch} {ztcl::location cancel}}
        example {catch {ztcl::location get -timeout 5000 -command puts} msg; set msg} {the location is not available on this platform}
        error {ztcl::location get} {wrong # args: should be "ztcl::location get ?-accuracy best|balanced|low? ?-timeout ms? -command script"} {TCL WRONGARGS}
        error {ztcl::location get -accuracy gps -command puts} {bad accuracy "gps": must be best, balanced, or low} NONE
        error {ztcl::location get -timeout 4000000 -command puts} {bad timeout "4000000": must be 0 to 3600000 milliseconds} {ZTCL LOCATION VALUE}
        option -accuracy {
            type {best, balanced, or low}
            summary {Sets the accuracy of the position: the GPS, about 100 meters, or about 3 kilometers.}
        }
        option -timeout {
            type {integer}
            summary {Gives `{error timeout}` when no position comes in that many milliseconds.}
        }
    }

    subcommand watch {
        synopsis {ztcl::location watch ?-accuracy best|balanced|low? ?-distance M? ?-interval MS? -command SCRIPT}
        summary {Runs a script at each move.}
        description {
            Gives a handle, and runs SCRIPT with the dict of a position appended at each new position, from the event loop, as `get` does. An error, such as `{error denied}`, ends the handle.

            `-distance M` gives the least move in meters between two positions, and `-interval MS` the least time between two of them, where the platform has it. While a watch is active, the event loop wakes at least every 20 milliseconds, since the host gives the positions from its own thread. The interpreter stops each watch when it ends.
        }
        returns {A handle, such as `location1`.}
        see {{ztcl::location cancel} vwait}
        example {catch {ztcl::location watch -distance 10 -command puts} msg; set msg} {the location is not available on this platform}
        error {ztcl::location watch -distance -1 -command puts} {bad distance "-1": must be 0 to 10000000 meters} {ZTCL LOCATION VALUE}
        error {ztcl::location watch -timeout 5 -command puts} {bad option "-timeout": must be -accuracy, -command, -distance, or -interval} NONE
        option -accuracy {
            type {best, balanced, or low}
            summary {Sets the accuracy of the positions: the GPS, about 100 meters, or about 3 kilometers.}
        }
        option -distance {
            type {integer}
            summary {Sets the least move in meters between two positions.}
        }
        option -interval {
            type {integer}
            summary {Sets the least time in milliseconds between two positions.}
        }
    }

    subcommand cancel {
        synopsis {ztcl::location cancel HANDLE}
        summary {Stops a handle.}
        description {Stops the handle of `request`, `get`, or `watch`: its script runs no more. A handle that ended is no error.}
        returns {An empty string.}
        see {{ztcl::location watch}}
        example {ztcl::location cancel location7} {}
        error {ztcl::location cancel x1} {bad handle "x1"} {ZTCL LOCATION HANDLE}
    }
}
