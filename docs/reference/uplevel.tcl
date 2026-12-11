# The command reference: uplevel. The format is in
# docs/dev/reference-format.md.

command uplevel {
    area control
    since 1.0.0-beta.1
    synopsis {uplevel ?LEVEL? ARG ?ARG ...?}
    summary {Runs a script in the scope of a caller.}
    description {
        Joins the ARG words as `eval` does and runs the result in the scope of a caller: its variables are the variables of that caller. Code that makes a new control command, such as a loop with a body of the caller, uses it.

        LEVEL is the count of levels up from the current proc: `1` (the default) is the caller and `2` is its caller. `#N` is a level counted from the top: `#0` is the global scope. `0` is the current scope. A LEVEL above the top is an error.

        The first ARG is LEVEL only when it is an integer or starts with `#`. Each other word is the first ARG of the script, so `uplevel x` runs the command `x` in the caller. A negative integer such as `-1` is the first ARG of the script.

        The result and an error of the script are the result and the error of `uplevel`.
    }
    returns {The result of the script.}
    see {upvar eval {info level} global namespace}
    argument LEVEL {
        type level
        default 1
        optional
        summary {The scope: N levels up, or `#N` from the top.}
    }
    argument ARG {
        type script
        repeats
        summary {A part of the script, joined as by `concat`.}
    }
    example {
        proc setInCaller {} {uplevel 1 {set made yes}}
        setInCaller
        set made
    } yes
    example {
        proc f {} {set loc 1; g}
        proc g {} {uplevel 1 {set loc}}
        f
    } 1 -note {g reads loc of f, its caller.}
    example {
        proc f2 {} {g2}
        proc g2 {} {uplevel #0 {info level}}
        f2
    } 0 -note {#0 is the global scope.}
    example {
        set x 1
        proc inc {} {uplevel 1 incr x}
        inc
    } 2
    example {
        proc repeat {n body} {for {set i 0} {$i < $n} {incr i} {uplevel 1 $body}}
        set s ""
        repeat 3 {append s ab}
        set s
    } ababab -note {A new loop command: the body runs in the scope of the caller.}
    error {uplevel} {wrong # args: should be "uplevel ?level? command ?arg ...?"} {TCL WRONGARGS}
    error {uplevel 1 {set a}} {bad level "1"} {TCL LOOKUP LEVEL 1} -note {At the global scope there is no caller.}
    error {uplevel #5 {set a}} {bad level "#5"} {TCL LOOKUP LEVEL #5}
    error {uplevel x} {bad level "1"} {TCL LOOKUP LEVEL 1} -note {x is not a level, so the level is 1, which the global scope does not have.}
    error {proc p {} {uplevel 0.5 {}}; p} {bad level "0.5"} {TCL LOOKUP LEVEL 0.5} -note {A word that starts with a digit is a level.} -tcl 8.6
    error {proc p {} {uplevel 0.5 {}}; p} {invalid command name "0.5"} {TCL LOOKUP COMMAND 0.5} -note {In Tcl 9.1 a word that is not a level is the first word of the script.} -tcl 9.1
}
