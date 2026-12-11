# The command reference: tailcall. The format is in
# docs/dev/reference-format.md.

command tailcall {
    area procs
    since 1.0.0-beta.1
    synopsis {tailcall COMMAND ?ARG ...?}
    summary {Ends the current proc and runs a command in its place.}
    description {
        Ends the proc or the lambda that runs it, and then runs COMMAND with the ARG words in the scope of the caller, as if the caller had called it. The result of COMMAND is the result of the proc. The frame of the proc is gone before COMMAND runs, so a recursion with `tailcall` does not grow the stack and has no limit of depth.

        The words are read in the proc, so the values of its local variables are in them. COMMAND is looked up in the namespace of the proc. The code after `tailcall` in the proc does not run.

        `tailcall` works only in a proc, a lambda, or a method.
    }
    returns {The result of COMMAND, as the result of the proc.}
    see {return proc apply uplevel coroutine}
    argument COMMAND {
        type {command name}
        summary {The command to run in place of the proc.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {An argument of COMMAND.}
    }
    example {
        proc down {n} {if {$n == 0} {return done}; tailcall down [incr n -1]}
        down 100000
    } done -note {A plain recursion of this depth stops with "too many nested evaluations".}
    example {
        proc tl {} {tailcall list a b; return never}
        tl
    } {a b}
    example {
        proc lvl {} {set x 1; tailcall info level}
        proc caller {} {lvl}
        caller
    } 1 -note {info level runs at the level of caller.}
    example {
        proc tl2 {} {set x 1; tailcall info exists x}
        tl2
    } 0 -note {The local x is gone when the command runs.}
    example {
        namespace eval tn {proc helper {} {return h}; proc go {} {tailcall helper}}
        tn::go
    } h
    example {apply {{} {tailcall string toupper ab}}} AB
    error {tailcall set a 1} {tailcall can only be called from a proc, lambda or method} {TCL TAILCALL ILLEGAL}
    example {proc t0 {} {tailcall; return kept}; t0} {} -note {With no words, tailcall clears a call that an earlier tailcall scheduled, and the proc ends with an empty result.}
    error {proc t1 {} {tailcall nosuch}; t1} {invalid command name "nosuch"} {TCL LOOKUP COMMAND nosuch}
}
