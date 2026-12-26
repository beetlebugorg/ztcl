# The command reference: ztcl::process. The format is in
# docs/dev/reference-format.md.

command ztcl::process {
    area ztcl
    since 1.0.0-beta.28
    capability exec
    flags {--allow exec,channels}
    synopsis {ztcl::process SUBCOMMAND ?ARG ...?}
    summary {Waits for a background process and gives its exit code and its peak memory.}
    description {
        The command for the processes of `exec ... &` and `open "|..."`. It is there with the capability `exec`, in each Tcl release.
    }
    returns {The result of the subcommand.}
    page modules/process/
    see {exec pid tcl::process}
    example {dict get [ztcl::process wait [exec sh -c {exit 3} &]] code} 3 -platform unix
    error {ztcl::process} {wrong # args: should be "ztcl::process subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::process nope} {unknown or ambiguous subcommand "nope": must be wait} {TCL LOOKUP SUBCOMMAND nope}

    subcommand wait {
        synopsis {ztcl::process wait ?-timeout MS? PID}
        summary {Waits for a background process and gives a dict of its end.}
        description {
            Gives a dict. `state` is `exited` with the exit code in `code`, `killed` with the name of the signal in `signal`, or `running` when `-timeout` ends first. `peak` is the peak resident set of the process in bytes: `getrusage` on Linux and macOS, and the peak working set on Windows. On Linux the count starts with the memory of the ztcl process at the start of the program.

            The wait obeys the compute limit, a cancel, and the time limit of `exec`. The command knows the last 256 processes that `exec` dropped from `tcl::process`, so a script can wait for several processes in any order. After more than that, the record is lost, and the command gives an error.
        }
        returns {A dict.}
        argument PID {
            type integer
            summary {The id of a process of this interpreter.}
        }
        option -timeout {
            value MS
            type integer
            summary {Ends the wait after MS milliseconds.}
            description {When the process still runs after MS milliseconds, the result is `state running`, and the process goes on. With 0 the command does not wait.}
            example {
                set pid [exec sleep 5 &]
                ztcl::process wait -timeout 0 $pid
            } {state running} -platform unix
            error {ztcl::process wait -time 5 1} {bad option "-time": must be -timeout} {TCL LOOKUP INDEX option -time}
        }
        example {
            set pid [exec sh -c {exit 0} &]
            set r [ztcl::process wait $pid]
            list [dict get $r state] [dict get $r code] [expr {[dict get $r peak] > 0}]
        } {exited 0 1} -platform unix
        error {ztcl::process wait 1} {no record of the process 1: it is no process of `exec ... &` or `open "|..."` of this interpreter, or 256 others ended after it} {ZTCL PROCESS PID}
        error {ztcl::process wait x} {expected integer but got "x"} {TCL VALUE NUMBER}
    }
}
