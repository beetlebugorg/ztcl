# The command reference: timerate. The format is in
# docs/dev/reference-format.md.

command timerate {
    area time
    since 1.0.0-beta.1
    capability clock
    flags {--allow clock}
    synopsis {timerate ?-direct? ?-calibrate? ?-overhead MICROSECONDS? SCRIPT ?TIME ?MAXCOUNT??}
    summary {Runs a script for a time and gives the time of one run, the count of runs, and the rate.}
    description {
        Runs SCRIPT again and again in the current scope until TIME milliseconds of the wall clock pass or MAXCOUNT runs are done. The result is a list of 8 elements, in pairs of a number and its unit:

        - the mean time of one run, with the unit `µs/#`;
        - the count of runs, with the unit `#`;
        - the count of runs in one second, with the unit `#/sec`;
        - the net time of all runs in milliseconds, with the unit `net-ms`.

        The script runs at least once, also with a TIME of 0. A MAXCOUNT of 0 runs it no time, and each number of the result is 0. `break` in SCRIPT ends the runs, and the result counts the runs until then. An error in SCRIPT ends the runs with that error.

        The numbers come from the wall clock, so they change from run to run. `timerate` needs the capability `clock`. With no `clock`, the command does not exist.
    }
    returns {A list: the microseconds of one run, `µs/#`, the count, `#`, the rate, `#/sec`, the net milliseconds, and `net-ms`.}
    see {time clock}
    difference {ztcl accepts the flag `-direct` of Tcl and ignores it.}
    argument SCRIPT {
        type script
        summary {The script to measure.}
    }
    argument TIME {
        type integer
        default 1000
        optional
        summary {The time of the runs in milliseconds.}
    }
    argument MAXCOUNT {
        type integer
        optional
        summary {The most runs, with no limit by default.}
    }
    example {llength [timerate {set a 1} 10]} 8
    example {lmap {n unit} [timerate {set a 1} 10] {set unit}} {µs/# # #/sec net-ms}
    example {
        set n 0
        timerate {incr n} 1000 5
        set n
    } 5 -note {MAXCOUNT ends the runs before TIME.}
    example {lindex [timerate {set a 1} 1000 5] 2} 5
    example {timerate {set a 1} 0 0} {0 µs/# 0 # 0 #/sec 0 net-ms}
    example {
        set n 0
        timerate {if {[incr n] == 3} break} 1000
        set n
    } 3
    error {timerate} {wrong # args: should be "timerate ?-direct? ?-calibrate? ?-overhead double? command ?time ?max-count??"} {TCL WRONGARGS}
    error {timerate {set a 1} x} {expected integer but got "x"} {TCL VALUE NUMBER}
    error {timerate {set a 1} 10 x} {expected integer but got "x"} {TCL VALUE NUMBER}
    error {timerate {error boom} 10} boom NONE

    option -overhead {
        value MICROSECONDS
        type number
        default {the overhead of the last `-calibrate`, else 0}
        summary {Subtracts a fixed time from each run.}
        description {MICROSECONDS is a time to subtract from each run, such as the cost of the loop itself. The net time is the total time less MICROSECONDS for each run, and it is never below 0. With no `-overhead`, the overhead is the one that the last `timerate -calibrate` of the interp measured; `-overhead 0` measures with none.}
        example {llength [timerate -overhead 0.5 {set a 1} 10000 3]} 8
        example {expr {[lindex [timerate -overhead 1000000 {set a 1} 10000 3] 6] == 0}} 1 -note {An overhead larger than the time of each run gives a net time of 0.}
        error {timerate -overhead x {set a 1} 10} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {timerate -overhead} {wrong # args: should be "timerate ?-direct? ?-calibrate? ?-overhead double? command ?time ?max-count??"} {TCL WRONGARGS}
    }
    option -direct {
        type flag
        summary {Accepted for Tcl and has no effect in ztcl.}
        description {ztcl accepts the flag for scripts written for Tcl, and runs SCRIPT the same way with or with no `-direct`.}
        example {lindex [timerate -direct {set a 1} 10000 3] 2} 3
        noerrors {A flag has no value to check.}
    }
    option -calibrate {
        type flag
        summary {Measures the overhead of one run, for the next calls.}
        description {Runs SCRIPT, usually an empty script, as a measure, and keeps the mean time of one run as the overhead of the interp: each later `timerate` with no `-overhead` subtracts it from each run. The result is a list of 8 elements: the overhead with the unit `µs/#-overhead`, the time of one run with the unit `µs/#`, the count with `#`, and the rate with `#/sec`. It has no net time.}
        example {lindex [timerate -calibrate {} 10000 4] 4} 4
        example {lindex [timerate -calibrate {} 10000 4] 1} µs/#-overhead
        noerrors {A flag has no value to check.}
    }
}
