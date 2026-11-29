# The command reference: tcl::unsupported::corotype. The format is in
# docs/dev/reference-format.md.

command tcl::unsupported::corotype {
    area procs
    since 1.0.0-beta.1
    synopsis {tcl::unsupported::corotype CORONAME}
    summary {Tells how a coroutine waits: in yield, in yieldto, or active.}
    description {
        Gives `yield` when the coroutine CORONAME waits in `yield`, `yieldto` when it waits in `yieldto`, and `active` while it runs, for a call from the coroutine itself. A name that is not a coroutine is an error.

        The command is in the namespace `tcl::unsupported` because Tcl does not promise to keep it.
    }
    returns {`yield`, `yieldto`, or `active`.}
    see {coroutine yield yieldto {info coroutine}}
    argument CORONAME {
        type {command name}
        summary {A coroutine.}
    }
    example {
        coroutine c apply {{} {yield}}
        tcl::unsupported::corotype c
    } yield
    example {
        coroutine c11 apply {{} {yieldto list}}
        tcl::unsupported::corotype c11
    } yieldto
    example {
        coroutine c12 apply {{} {yield [tcl::unsupported::corotype [info coroutine]]}}
    } active
    error {tcl::unsupported::corotype nope} {can only get coroutine type of a coroutine} NONE
    error {tcl::unsupported::corotype set} {can only get coroutine type of a coroutine} NONE
    error {tcl::unsupported::corotype} {wrong # args: should be "corotype coroName"} {TCL WRONGARGS}
}
