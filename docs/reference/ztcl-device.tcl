# The command reference: ztcl::device. The format is in
# docs/dev/reference-format.md.

command ztcl::device {
    area ztcl
    since 1.0.0-beta.6
    capability device
    flags {--allow device}
    synopsis {ztcl::device SUBCOMMAND ?ARG ...?}
    summary {Gives the vibration, the haptics, the battery, and the network state of a phone.}
    description {
        The device services of a phone: a vibration, a haptic feedback, the battery, and the network state, and watches of the battery and the network. The command is not a package: it exists when the embedder turns on the capability `device`, and a child interp has it only when its parent has it.

        The services come from `Interp.device_host` of the embedder, which ztk fills on Android and iOS. A host with no service for a subcommand, as the `ztcl` program on a desktop, gives the error `ZTCL DEVICE UNAVAILABLE`.

        The examples of this page run with `--allow device` and no host, so each one is an error.
    }
    returns {The result of the subcommand.}
    page modules/device/
    see {ztcl::notify}
    example {catch {ztcl::device battery} msg opts; list $msg [dict get $opts -errorcode]} {{the battery is not available on this platform} {ZTCL DEVICE UNAVAILABLE}}
    error {ztcl::device} {wrong # args: should be "ztcl::device subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::device bogus} {unknown or ambiguous subcommand "bogus": must be battery, cancel, haptic, network, vibrate, or watch} {TCL LOOKUP SUBCOMMAND}

    subcommand battery {
        synopsis {ztcl::device battery}
        summary {Gives the level and the state of the battery.}
        description {Gives a dict: `level`, the charge in percent from 0 to 100, or -1 when the host has no level, and `state`: `charging`, `full`, `unplugged`, or `unknown`. iOS gives the level in steps of 5%, and its Simulator gives -1 and `unknown`.}
        returns {A dict with the keys `level` and `state`.}
        see {{ztcl::device watch}}
        example {catch {ztcl::device battery} msg; set msg} {the battery is not available on this platform} -note {A host with no battery service, as a desktop.}
        error {ztcl::device battery} {the battery is not available on this platform} {ZTCL DEVICE UNAVAILABLE}
        error {ztcl::device battery x} {wrong # args: should be "ztcl::device battery"} {TCL WRONGARGS}
    }

    subcommand network {
        synopsis {ztcl::device network}
        summary {Gives the state of the network.}
        description {Gives a dict: `connected` (1 or 0), `type` (`wifi`, `cellular`, `ethernet`, or `none`), `metered` (1 for a network that costs), and `constrained` (1 in the Low Data Mode of iOS or the Data Saver of Android).}
        returns {A dict with the keys `connected`, `type`, `metered`, and `constrained`.}
        see {{ztcl::device watch}}
        example {catch {ztcl::device network} msg; set msg} {the network state is not available on this platform} -note {A host with no network service, as a desktop.}
        error {ztcl::device network} {the network state is not available on this platform} {ZTCL DEVICE UNAVAILABLE}
        error {ztcl::device network x} {wrong # args: should be "ztcl::device network"} {TCL WRONGARGS}
    }

    subcommand vibrate {
        synopsis {ztcl::device vibrate MS}
        synopsis {ztcl::device vibrate -pattern LIST}
        summary {Vibrates the device.}
        description {Vibrates for MS milliseconds, or with LIST, a pattern of times on and off: on, off, on, and so on. A time is 0 to 10,000 milliseconds, and a pattern has 1 to 64 times. On iOS a time or a pattern needs Core Haptics (iPhone 8 and later); `ztcl::device haptic` works on each phone.}
        returns {An empty string.}
        see {{ztcl::device haptic}}
        argument MS {
            type integer
            summary {The time, 0 to 10,000 milliseconds.}
        }
        error {ztcl::device vibrate 200} {vibration is not available on this platform} {ZTCL DEVICE UNAVAILABLE}
        example {catch {ztcl::device vibrate 200} msg; set msg} {vibration is not available on this platform} -note {A host with no vibrator, as a desktop.}
        error {ztcl::device vibrate 20000} {bad time of vibration "20000": must be 0 to 10000 milliseconds} {ZTCL DEVICE VALUE}
        error {ztcl::device vibrate -pattern {}} {a pattern of vibration has 1 to 64 times} {ZTCL DEVICE VALUE}
        error {ztcl::device vibrate} {wrong # args: should be "ztcl::device vibrate ms|-pattern list"} {TCL WRONGARGS}
    }

    subcommand haptic {
        synopsis {ztcl::device haptic KIND}
        summary {Gives a haptic feedback.}
        description {Gives one haptic feedback of the system: `light`, `medium`, or `heavy` for an impact, and `success`, `warning`, or `error` for the end of a task.}
        returns {An empty string.}
        see {{ztcl::device vibrate}}
        argument KIND {
            type word
            summary {The kind of feedback.}
            choice light {A light impact.}
            choice medium {A medium impact.}
            choice heavy {A heavy impact.}
            choice success {A task ended well.}
            choice warning {A task needs care.}
            choice error {A task failed.}
        }
        example {catch {ztcl::device haptic light} msg; set msg} {haptics is not available on this platform} -note {A host with no haptics, as a desktop.}
        error {ztcl::device haptic light} {haptics is not available on this platform} {ZTCL DEVICE UNAVAILABLE}
        error {ztcl::device haptic tap} {bad haptic "tap": must be light, medium, heavy, success, warning, or error} NONE
    }

    subcommand watch {
        synopsis {ztcl::device watch battery|network -command SCRIPT}
        summary {Runs a script at each change of the battery or the network.}
        description {
            Gives a handle, and runs SCRIPT at each change of the battery or of the network, with the dict of `ztcl::device battery` or `network` appended as one word. The first change comes soon after the call. The scripts run from the event loop, so a script with no `vwait` and no Tk never sees them.

            While a watch is active, the event loop wakes at least every 20 milliseconds, since the host gives the readings from its own thread. The interpreter stops each watch when it ends.
        }
        returns {A handle, such as `device1`.}
        see {{ztcl::device cancel} vwait}
        example {catch {ztcl::device watch network -command {puts}} msg; set msg} {the network state is not available on this platform} -note {A host with no network service, as a desktop.}
        error {ztcl::device watch battery -command {puts}} {the battery is not available on this platform} {ZTCL DEVICE UNAVAILABLE}
        error {ztcl::device watch gps -command {puts}} {bad watch "gps": must be battery or network} NONE
        error {ztcl::device watch battery} {wrong # args: should be "ztcl::device watch battery|network -command script"} {TCL WRONGARGS}
    }

    subcommand cancel {
        synopsis {ztcl::device cancel HANDLE}
        summary {Stops a watch.}
        description {Stops the watch of HANDLE: its script runs no more. A handle that ended, or that no watch has now, is no error.}
        returns {An empty string.}
        see {{ztcl::device watch}}
        example {ztcl::device cancel device7} {}
        error {ztcl::device cancel x1} {bad handle "x1"} {ZTCL DEVICE HANDLE}
    }
}
