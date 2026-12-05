# The command reference: tcl::unsupported::inject. The format is in
# docs/dev/reference-format.md.

command tcl::unsupported::inject {
    area procs
    since 1.0.0-beta.1
    synopsis {tcl::unsupported::inject CORONAME COMMAND ?ARG ...?}
    summary {Puts a command in a waiting coroutine, to run with its own words at the next resume.}
    description {
        Puts COMMAND with the ARG words in the coroutine CORONAME, which waits in `yield` or `yieldto`. At the next call of the coroutine, the command runs in the coroutine with its own words only, and then the coroutine goes on: the `yield` gives the result of the command in place of the value of the call. With more than one command, the last one to run is the first one injected, and its result is the result of the `yield`.

        It is the form of Tcl 8.6 of `coroinject`, and it is in both releases. The command is in the namespace `tcl::unsupported` because Tcl does not promise to keep it.
    }
    returns {An empty string.}
    see {coroinject coroprobe coroutine}
    difference {Tcl 9.1 has no `tcl::unsupported::inject`. Here it is in both releases.}
    argument CORONAME {
        type {command name}
        summary {A coroutine that waits.}
    }
    argument COMMAND {
        type {command name}
        summary {The command to run at the next resume.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of COMMAND.}
    }
    example {
        coroutine c apply {{} {yield; return $::x}}
        set x 1
        tcl::unsupported::inject c set ::x 2
        c
    } 2 -note {The injected set runs before the coroutine reads x.}
    example {
        coroutine c14 apply {{} {set v [yield]; return $v}}
        tcl::unsupported::inject c14 list injected
        c14 real
    } injected -note {The result of the injected command is the result of the yield.}
    error {tcl::unsupported::inject nope set x 1} {can only inject a command into a coroutine} NONE
    error {coroutine w apply {{} yield}; tcl::unsupported::inject w} {wrong # args: should be "inject coroName cmd ?arg1 arg2 ...?"} {TCL WRONGARGS}
}
