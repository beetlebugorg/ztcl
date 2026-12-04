# The command reference: time. The format is in
# docs/dev/reference-format.md.

command time {
    area time
    since 1.0.0-beta.1
    capability clock
    flags {--allow clock}
    synopsis {time SCRIPT ?COUNT?}
    summary {Runs a script a count of times and gives the mean time of one run.}
    description {
        Runs SCRIPT COUNT times in the current scope, and gives the mean time of one run in microseconds, in the form `N microseconds per iteration`. The mean is an integer when the total divides by COUNT, and a number with two decimals otherwise. A COUNT of 0 or less runs SCRIPT no time and gives `0 microseconds per iteration`.

        The time is the time of the wall clock, so it changes from run to run. An error in SCRIPT ends the runs with that error.

        `time` needs the capability `clock`. With no `clock`, the command does not exist. For a measure with a time limit in place of a count, use `timerate`.
    }
    returns {The text `N microseconds per iteration`.}
    see {timerate clock}
    argument SCRIPT {
        type script
        summary {The script to measure.}
    }
    argument COUNT {
        type integer
        default 1
        optional
        summary {The count of runs.}
    }
    example {regexp {^[0-9.]+ microseconds per iteration$} [time {set a 1}]} 1
    example {
        set n 0
        time {incr n} 5
        set n
    } 5 -note {SCRIPT runs COUNT times.}
    example {time {set a 1} 0} {0 microseconds per iteration}
    example {time {set a 1} -5} {0 microseconds per iteration}
    error {time} {wrong # args: should be "time command ?count?"} {TCL WRONGARGS}
    error {time {set a 1} x} {expected integer but got "x"} {TCL VALUE NUMBER} -tcl 9.1
    error {time {set a 1} x} {expected integer but got "x"} {TCL VALUE INTEGER} -tcl 8.6
    error {time {error boom}} boom NONE
}
