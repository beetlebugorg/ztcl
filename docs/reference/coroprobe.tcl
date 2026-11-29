# The command reference: coroprobe. The format is in
# docs/dev/reference-format.md.

command coroprobe {
    area procs
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {coroprobe CORONAME COMMAND ?ARG ...?}
    summary {Runs a command now in a waiting coroutine and gives its result.}
    description {
        Runs COMMAND with the ARG words in the coroutine CORONAME, in the place where it waits, and gives the result. The command sees the local variables of the coroutine, so it can read or change its state. The coroutine still waits after it, and the next call goes on as before.

        An error of COMMAND is the error of `coroprobe`, and the coroutine still waits.

        The command is in Tcl 9.1 only.
    }
    returns {The result of COMMAND.}
    see {coroinject coroutine yield}
    argument CORONAME {
        type {command name}
        summary {A coroutine that waits.}
    }
    argument COMMAND {
        type {command name}
        summary {The command to run in the coroutine.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of COMMAND.}
    }
    example {
        coroutine c apply {{} {set n 5; yield; return $n}}
        coroprobe c set n
    } 5
    example {c} 5 -note {The coroutine goes on as before.}
    example {
        coroutine c2 apply {{} {set n 1; yield; return $n}}
        coroprobe c2 set n 9
        c2
    } 9 -note {The probe changed the local n.}
    error {coroprobe nope set x} {can only inject a probe command into a coroutine} NONE
    error {coroutine w apply {{} yield}; coroprobe w} {wrong # args: should be "coroprobe coroName cmd ?arg1 arg2 ...?"} {TCL WRONGARGS}
    error {coroutine c20 apply {{} {yield; error inner}}; coroprobe c20 error probe} probe NONE
}
