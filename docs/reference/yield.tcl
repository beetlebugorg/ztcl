# The command reference: yield. The format is in
# docs/dev/reference-format.md.

command yield {
    area procs
    since 1.0.0-beta.1
    synopsis {yield ?VALUE?}
    summary {Stops the coroutine that runs it and gives a value to its caller.}
    description {
        Stops the coroutine that runs it, and gives VALUE, or an empty string, as the result of the call that ran the coroutine: `coroutine` the first time, and the command of the coroutine after that.

        The next call of the coroutine goes on after the `yield`. Its argument is the result of `yield`, or an empty string when the call has no argument. The local variables of the coroutine keep their values between the calls.

        `yield` works only in a coroutine.
    }
    returns {The argument of the next call of the coroutine.}
    see {coroutine yieldto {info coroutine}}
    argument VALUE {
        type string
        default {an empty string}
        optional
        summary {The result of the call that ran the coroutine.}
    }
    example {
        coroutine c apply {{} {set got [yield first]; return "got $got"}}
    } first
    example {c hello} {got hello}
    example {
        list [coroutine ids apply {{} {set i 0; while 1 {yield [incr i]}}}] [ids] [ids]
    } {1 2 3}
    example {
        coroutine e apply {{} {yield; return done}}
    } {} -note {A yield with no VALUE gives an empty string.}
    error {yield} {yield can only be called in a coroutine} {TCL COROUTINE ILLEGAL_YIELD}
    error {yield 1 2} {wrong # args: should be "yield ?returnValue?"} {TCL WRONGARGS}
}
