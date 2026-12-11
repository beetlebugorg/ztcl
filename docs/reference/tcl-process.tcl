# The command reference: tcl::process. The format is in
# docs/dev/reference-format.md.

command tcl::process {
    area system
    since 1.0.0-beta.18
    tcl 9.1
    capability exec
    flags {--allow exec,file,channels}
    synopsis {tcl::process SUBCOMMAND ?ARG ...?}
    summary {Lists and collects the status of the processes that `exec` starts in the background.}
    description {
        The processes of `exec ... &` stay in a table until the script purges them. A process that ended keeps its status in the table. The command exists only with the capability `exec`.
    }
    returns {The result of the subcommand.}
    see {exec pid}
    example {dict size [tcl::process status]} 0 -note {The table has no process yet.}
    error {tcl::process} {wrong # args: should be "tcl::process subcommand ?arg ...?"} {TCL WRONGARGS}
    error {tcl::process nope} {unknown or ambiguous subcommand "nope": must be autopurge, list, purge, or status} {TCL LOOKUP SUBCOMMAND nope}

    subcommand autopurge {
        synopsis {tcl::process autopurge ?FLAG?}
        summary {Tells or sets whether `exec` purges the ended processes.}
        description {
            With autopurge on, the default, each `exec` drops the processes that ended. With it off, `tcl::process purge` does it.
        }
        returns {The state as a boolean.}
        argument FLAG {
            type boolean
            optional
            summary {The new state.}
        }
        example {tcl::process autopurge} 1
        error {tcl::process autopurge a b} {wrong # args: should be "tcl::process autopurge ?flag?"} {TCL WRONGARGS}
        error {tcl::process autopurge x} {expected boolean value but got "x"} {TCL VALUE NUMBER}
    }
    subcommand list {
        synopsis {tcl::process list}
        summary {Lists the pids of the processes in the table.}
        description {
            The table has the running processes and the ended ones that were not purged.
        }
        returns {A list of pids.}
        example {tcl::process list} {}
        error {tcl::process list x} {wrong # args: should be "tcl::process list"} {TCL WRONGARGS}
    }
    subcommand purge {
        synopsis {tcl::process purge ?PIDS?}
        summary {Drops the ended processes from the table.}
        description {
            With PIDS, only those. A process that still runs stays. A pid that is not in the table is ignored.
        }
        returns {An empty string.}
        argument PIDS {
            type list
            optional
            summary {The pids to drop.}
        }
        example {tcl::process purge} {}
        error {tcl::process purge a b} {wrong # args: should be "tcl::process purge ?pids?"} {TCL WRONGARGS}
        error {tcl::process purge x} {expected integer but got "x"} {TCL VALUE NUMBER}
    }
    subcommand status {
        synopsis {tcl::process status ?-wait? ?--? ?PIDS?}
        summary {Gives the status of the processes.}
        description {
            Gives a dict of pid and status. A running process has an empty status. An ended process has `0`, or a list of `1`, a message, and an error code. With `-wait` the command waits for each process. The wait obeys the compute limit, a cancel, and the time limit of `exec`. A pid that is not an integer from 0 to 2147483647 gives an error. A pid that the system no longer knows gives an error.
        }
        returns {A dict.}
        argument PIDS {
            type list
            optional
            summary {The pids to report.}
        }
        option -wait {
            type flag
            summary {Waits until each process has ended.}
            description {The command returns when each process of PIDS, or each process of the table, has ended. A prefix of `-wait` is the option too.}
            example {tcl::process status -wait} {}
            error {tcl::process status -wait a b} {wrong # args: should be "::tcl::process::status ?switches? ?pids?"} {TCL WRONGARGS}
        }
        example {tcl::process status} {}
        error {tcl::process status x} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {tcl::process status -bogus} {bad switches "-bogus": must be -wait or --} {TCL LOOKUP INDEX switches -bogus}
    }
}
