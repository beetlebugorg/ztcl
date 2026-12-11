# The command reference: vwait. The format is in
# docs/dev/reference-format.md.

command vwait {
    area time
    since 1.0.0-beta.1
    capability event
    flags {--allow event}
    synopsis {vwait VARNAME}
    summary {Runs the event loop until a variable is set.}
    description {
        Runs the event loop: the timers of `after`, the idle scripts, and the handlers of `fileevent`, until a script of the loop sets VARNAME. Then `vwait` returns. A name with no `::` is a global variable, since the scripts of the loop run at the top level. VARNAME can be an element of an array, such as `a(k)`.

        When the loop has no timer and no channel handler left, and VARNAME is still not set, the wait can never end, and `vwait` gives an error.

        A new interpreter has no `vwait`: the host turns on the capability `event`.
    }
    returns {An empty string.}
    see {after update fileevent}
    difference {ztcl has only the form with one variable name, in Tcl 8.6 and in Tcl 9.1.}
    argument VARNAME {
        type {variable name}
        summary {The variable to wait for.}
    }
    example {after 5 {set ::e 1}; vwait e} {}
    example {after 10 {set ::done 1}; vwait done; set done} 1
    example {after 5 {set ::a(k) 1}; vwait a(k); set a(k)} 1
    example {
        set n 0
        after 5 {incr ::n}
        after 5 {incr ::n}
        after 50 {set ::stop 1}
        vwait stop
        set n
    } 2 -note {Each timer before the set runs in the wait.}
    error {vwait nosuch} {can't wait for variable "nosuch": would wait forever} NONE -note {The loop has no timer and no handler.}
    error {vwait} {wrong # args: should be "vwait name"} {TCL WRONGARGS} -tcl 8.6
    example {vwait} {} -tcl 9.1 -note {With no argument, Tcl 9.1 returns at once.}
    error {vwait a b} {wrong # args: should be "vwait name"} {TCL WRONGARGS}
}
