# The command reference: coroutine. The format is in
# docs/dev/reference-format.md.

command coroutine {
    area procs
    since 1.0.0-beta.1
    synopsis {coroutine NAME COMMAND ?ARG ...?}
    summary {Makes a command that runs a command step by step, up to each yield.}
    description {
        Makes the command NAME, and runs COMMAND with the ARG words in a new context: the coroutine. COMMAND runs until it calls `yield` or `yieldto`. Then the coroutine waits, and the value of that `yield` is the result of `coroutine`.

        Each call of NAME goes on from the `yield` where the coroutine waits. The argument of the call is the result of that `yield`, or an empty string with no argument. The call runs the coroutine to its next `yield`, and the value of that `yield` is the result of the call.

        When COMMAND returns, the coroutine ends: its result is the result of the last call, and the command NAME is gone. When COMMAND ends at once with no `yield`, `coroutine` gives its result and NAME is not made. An error in the coroutine is an error of the call, and ends the coroutine. `rename NAME {}` ends a waiting coroutine.

        COMMAND is often a proc or `apply` with a lambda. In the coroutine, `info coroutine` gives the full name of NAME. A NAME that is the name of a command replaces it.
    }
    returns {The value of the first `yield`, or the result of COMMAND when it ends with no `yield`.}
    see {yield yieldto coroinject coroprobe {info coroutine} tailcall}
    difference {The WebAssembly builds have no `coroutine` in this version: the error is "coroutine is not available on this target".}
    difference {A NAME in a namespace that does not exist makes the namespace. Tcl 8.6 gives the error `can't create procedure "NAME": unknown namespace`.}
    argument NAME {
        type {command name}
        summary {The name of the command of the coroutine.}
    }
    argument COMMAND {
        type {command name}
        summary {The command that the coroutine runs.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of COMMAND.}
    }
    example {coroutine gen apply {{} {yield 1; yield 2; return 3}}} 1
    example {gen} 2
    example {gen} 3 -note {The command returns, so the coroutine ends.}
    example {info commands gen} {}
    example {
        proc counter {} {set n 0; while 1 {incr n [yield $n]}}
        coroutine cnt counter
        list [cnt 5] [cnt 2]
    } {5 7} -note {The argument of each call is the result of yield.}
    example {coroutine c1 apply {{} {return now}}} now -note {With no yield, the result of COMMAND.}
    example {coroutine c4 apply {{} {yield [info coroutine]}}} ::c4
    example {
        coroutine c6 apply {{} {yield a}}
        rename c6 {}
        info commands c6
    } {}
    error {coroutine c} {wrong # args: should be "coroutine name cmd ?arg ...?"} {TCL WRONGARGS}
    error {coroutine c2 nosuch} {invalid command name "nosuch"} {TCL LOOKUP COMMAND nosuch}
    error {coroutine c3 apply {{} {error boom}}} boom NONE
    error {cnt 1 2} {wrong # args: should be "cnt ?arg?"} {TCL WRONGARGS}
    error {gen} {invalid command name "gen"} {TCL LOOKUP COMMAND gen} -note {The coroutine gen has ended.}
}
