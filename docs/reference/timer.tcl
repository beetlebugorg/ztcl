# The command reference: timer. The format is in
# docs/dev/reference-format.md.

command timer {
    area time
    since 1.0.0-beta.18
    tcl 9.1
    capability event
    flags {--allow event,clock}
    synopsis {timer SUBCOMMAND ?ARG ...?}
    summary {Runs a script at a time, or waits, with a unit of time.}
    description {
        The timer commands of Tcl 9.1. A time has a number and a unit: `us` or `microseconds`, `ms` or `milliseconds`, `s` or `seconds`. A unique prefix of a unit is enough. A negative number is 0.

        `timer in` counts from now on the monotonic clock. `timer at` takes a time of the wall clock, as `clock microseconds` gives it. A timer gives an ID such as `after#0`, the same IDs as `after`. `after cancel`, `after info`, and `timer cancel` work with them.

        A new interpreter has no `timer`: the host turns on the capability `event`. `timer at` and `timer sleep until` read the wall clock, so they need the capability `clock` too.
    }
    returns {The result of the subcommand.}
    see {after vwait clock}
    example {timer in 1 ms {set ::t 1}; vwait t; set t} 1
    error {timer nope} {unknown or ambiguous subcommand "nope": must be at, cancel, idle, in, info, or sleep} {TCL LOOKUP SUBCOMMAND nope}

    subcommand in {
        synopsis {timer in TIME UNIT SCRIPT}
        summary {Runs a script after a time from now.}
        description {
            Puts SCRIPT in the event loop. It runs after TIME in UNIT on the monotonic clock.
        }
        returns {The ID of the timer.}
        argument TIME {
            type integer
            summary {The time from now.}
        }
        argument UNIT {
            type string
            summary {One of `us`, `microseconds`, `ms`, `milliseconds`, `s`, `seconds`.}
        }
        argument SCRIPT {
            type script
            summary {The script to run.}
        }
        example {timer in 10 ms {set ::done 1}; vwait done; set done} 1
        error {timer in 0 bla x} {bad unit "bla": must be us, microseconds, milliseconds, ms, s, or seconds} {TCL LOOKUP INDEX unit bla}
    }
    subcommand at {
        synopsis {timer at TIME UNIT SCRIPT}
        summary {Runs a script at a time of the wall clock.}
        description {
            Puts SCRIPT in the event loop. It runs when the wall clock reaches TIME, which counts from the epoch in UNIT. A time in the past runs the script at once. A time too far away is an error.
        }
        returns {The ID of the timer.}
        argument TIME {
            type integer
            summary {The time of the wall clock.}
        }
        argument UNIT {
            type string
            summary {The unit of TIME.}
        }
        argument SCRIPT {
            type script
            summary {The script to run.}
        }
        example {timer at [expr {[clock microseconds] + 10000}] us {set ::done 1}; vwait done; set done} 1
        error {timer at x us {}} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {timer at} {wrong # args: should be "timer at time unit script"} {TCL WRONGARGS}
    }
    subcommand sleep {
        synopsis {timer sleep for TIME ?UNIT?}
        synopsis {timer sleep until TIME ?UNIT?}
        summary {Waits for a time, or until a time of the wall clock.}
        description {
            `for` waits TIME, by default in milliseconds. `until` waits until the wall clock reaches TIME, by default in seconds.
        }
        returns {An empty string.}
        argument TIME {
            type integer
            summary {The time.}
        }
        argument UNIT {
            type string
            optional
            summary {The unit of TIME.}
        }
        example {timer sleep for 1 ms} {}
        error {timer sleep junk 0 us} {bad option "junk": must be for or until} {TCL LOOKUP INDEX option junk}
    }
    subcommand idle {
        synopsis {timer idle SCRIPT}
        summary {Runs a script when the event loop has no other work.}
        description {
            As `after idle` with one script.
        }
        returns {The ID of the idle script.}
        argument SCRIPT {
            type script
            summary {The script to run.}
        }
        example {string match after#* [timer idle {set x 1}]} 1
        error {timer idle} {wrong # args: should be "timer idle script"} {TCL WRONGARGS}
    }
    subcommand cancel {
        synopsis {timer cancel ID}
        summary {Removes a timer or an idle script by its ID.}
        description {
            An ID that does not exist is not an error. Unlike `after cancel`, it takes no script.
        }
        returns {An empty string.}
        argument ID {
            type string
            summary {The ID that a timer command gave.}
        }
        example {timer cancel [timer in 1 s {set x 1}]} {}
        error {timer cancel} {wrong # args: should be "timer cancel id|script"} {TCL WRONGARGS}
    }
    subcommand info {
        synopsis {timer info ?ID?}
        summary {Lists the IDs of the timers, or tells one timer.}
        description {
            With no ID, gives the list of IDs. With an ID, gives the script and the kind: `idle`, `monotonic TIME`, or `wallclock TIME`, where TIME is in microseconds.
        }
        returns {A list.}
        argument ID {
            type string
            optional
            summary {The ID of a timer.}
        }
        example {lindex [timer info [timer idle {set x 1}]] 1} idle
        error {timer info nope} {event "nope" doesn't exist} {TCL LOOKUP EVENT nope}
    }
}
