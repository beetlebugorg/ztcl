# The command reference: pid. The format is in
# docs/dev/reference-format.md.

command pid {
    area system
    since 1.0.0-beta.1
    capability exec
    flags {--allow exec,file,channels}
    setup {
        # A shell of the host: /bin/sh, or cmd.exe on Windows. In host mode the separator of Windows is a backslash.
        set sh [expr {[file separator] eq "/" ? {/bin/sh -c} : {cmd.exe /c}}]
    }
    synopsis {pid ?CHANNEL?}
    summary {Gives the process id of the program, or the ids of the processes of a pipeline.}
    description {
        With no argument, gives the process id of the program that runs the interpreter. With CHANNEL, gives the list of the process ids of the pipeline of the channel, one id for each program, in the order of the pipeline. A channel of `open "|cmd"` has a pipeline, and each other channel, such as a file or `stdout`, gives an empty list.

        The command exists only with the capability `exec`, so a script with no capability reads no id of the host. The setup of the examples picks `/bin/sh -c`, or `cmd.exe /c` on Windows, as `sh`.
    }
    returns {An integer with no CHANNEL, or a list of integers.}
    see {exec open}
    argument CHANNEL {
        type {channel name}
        optional
        summary {A channel, such as one that `open "|cmd"` gives.}
    }
    example {string is integer -strict [pid]} 1
    example {
        set ch [open |[list {*}$sh "echo hi"]]
        set ids [pid $ch]
        set line [gets $ch]
        close $ch
        list [llength $ids] $line
    } {1 hi}
    example {
        set ch [open |[list {*}$sh "exit 0" | {*}$sh "exit 0"]]
        set ids [pid $ch]
        close $ch
        llength $ids
    } 2 -note {Two programs, so two ids.}
    example {pid stdout} {}
    error {pid nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL nosuch}
    error {pid a b} {wrong # args: should be "pid ?channelId?"} {TCL WRONGARGS} -tcl 8.6
    error {pid a b} {wrong # args: should be "pid ?channel?"} {TCL WRONGARGS} -tcl 9.1
}
