# The command reference: yieldto. The format is in
# docs/dev/reference-format.md.

command yieldto {
    area procs
    since 1.0.0-beta.1
    synopsis {yieldto COMMAND ?ARG ...?}
    summary {Stops the coroutine and runs a command in the place of its caller.}
    description {
        Stops the coroutine that runs it, and then runs COMMAND with the ARG words in the place of the call that ran the coroutine. The result of COMMAND is the result of that call. So the coroutine can hand the control to another command, such as another coroutine.

        The next call of the coroutine goes on after the `yieldto`. Its result is the list of each argument of that call: an empty list with no argument, and a list of one element with one argument. A call of the coroutine can have any count of arguments while it waits in `yieldto`.

        `yieldto` works only in a coroutine.
    }
    returns {The list of the arguments of the next call of the coroutine.}
    see {yield coroutine tailcall}
    argument COMMAND {
        type {command name}
        summary {The command to run in the place of the caller.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of COMMAND.}
    }
    example {
        coroutine c8 apply {{} {set r [yieldto list x]; return $r}}
    } x -note {The result of list x is the result of coroutine.}
    example {c8 a b c} {a b c} -note {The arguments of the call, as a list.}
    example {
        coroutine c9 apply {{} {set r [yieldto string toupper hi]; return [llength $r]}}
    } HI
    example {c9} 0
    example {
        coroutine c11 apply {{} {yieldto list}}
        tcl::unsupported::corotype c11
    } yieldto
    error {yieldto} {wrong # args: should be "yieldto command ?arg ...?"} {TCL WRONGARGS}
    error {yieldto list} {yieldto can only be called in a coroutine} {TCL COROUTINE ILLEGAL_YIELD}
}
