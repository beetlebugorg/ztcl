# The command reference: vwait. The format is in
# docs/dev/reference-format.md.

command vwait {
    area time
    since 1.0.0-beta.1
    capability event
    flags {--allow event,channels}
    synopsis {vwait ?OPTION ...? ?VARNAME ...?}
    summary {Runs the event loop until a variable is set.}
    description {
        Runs the event loop: the timers of `after`, the idle scripts, and the handlers of `fileevent`, until a script of the loop sets VARNAME, or unsets it. Then `vwait` returns. A name with no `::` is a global variable, since the scripts of the loop run at the top level. VARNAME can be an element of an array, such as `a(k)`.

        Tcl 8.6 takes one VARNAME and no option. Tcl 9.1 takes the options of TIP 455 and any count of names. There `vwait` waits for the first event: a set of a variable, a channel of `-readable` or `-writable` that is ready, or the end of the time of `-timeout`. With `-all` it waits for each event of a variable and a channel. An option that needs a value is a VARNAME when it is the last word, and `--` ends the options. With no argument, `vwait` returns at once.

        The result in Tcl 9.1 is the milliseconds left of `-timeout`, -1 when the time ran out, or an empty string with no `-timeout`. With `-extended` it is a list of the events in the order that they came: `variable NAME`, `readable CHANNEL`, and `writable CHANNEL`, and `timeleft N` at the end with a `-timeout`.

        When the loop has nothing left that can end the wait, the wait can never end, and `vwait` gives an error.

        A new interpreter has no `vwait`: the host turns on the capability `event`.

        A host that runs the events from its own loop, such as `ztcl-host.wasm` in a browser, has no wait. There `vwait` gives the error `can't wait for variable "NAME": the host runs the events` in Tcl 8.6 and in Tcl 9.1, unless the host gives a step of its own loop (`event.Host.step`), which `vwait` of Tcl 9.1 runs in place of the loop of ztcl.
    }
    returns {An empty string in Tcl 8.6. In Tcl 9.1, the time left or the list of `-extended`.}
    see {after update fileevent}
    difference {Tcl waits for ever when nothing can end the wait. ztcl gives an error, so a script cannot hang the host.}
    argument VARNAME {
        type {variable name}
        optional
        repeats
        summary {A variable to wait for.}
    }
    option -all {
        type flag
        tcl 9.1
        summary {Waits for each variable and channel, not for the first.}
        description {Without `-all`, the first event ends the wait. With it, the wait goes on until each variable is set and each channel is ready, or until the time of `-timeout` runs out.}
        example {after 5 {set ::p 1}; after 6 {set ::q 1}; vwait -extended -all q p} {variable p variable q}
        error {vwait -all -timeout 5} {} NONE -note {Nothing to wait for with `-all` and a time gives an empty error, as in Tcl 9.1.}
    }
    option -extended {
        type flag
        tcl 9.1
        summary {Gives the list of the events in place of the time left.}
        description {The result is a list of pairs: `variable NAME`, `readable CHANNEL`, or `writable CHANNEL` for each event, in the order that they came, then `timeleft N` with a `-timeout`.}
        example {after 5 {set ::r 1}; vwait -extended r} {variable r}
        example {vwait -extended -timeout 5 nosuch} {timeleft -1}
        noerrors {A flag.}
    }
    option -nofileevents {
        type flag
        tcl 9.1
        summary {Holds back the handlers of channels while it waits.}
        description {The handlers of `fileevent` do not run while `vwait` waits. They run at a later wait.}
        example {vwait -nofileevents -timeout 5 nosuch} -1
        noerrors {A flag.}
    }
    option -noidleevents {
        type flag
        tcl 9.1
        summary {Holds back the idle scripts while it waits.}
        description {The scripts of `after idle` do not run while `vwait` waits. They run at a later wait or `update`.}
        example {after idle {set ::i 1}; vwait -noidleevents -timeout 5 i} -1 -note {The idle script runs at the next wait or `update`.}
        error {vwait -nofileevents -noidleevents -notimerevents -nowindowevents x} {can't wait: would block forever} {TCL EVENT NO_SOURCES}
    }
    option -notimerevents {
        type flag
        tcl 9.1
        summary {Holds back the timers of `after` while it waits.}
        description {The timers of `after` do not run while `vwait` waits. With all four `-no` options, nothing can end the wait, and `vwait` gives an error.}
        example {after idle {set ::i 1}; vwait -notimerevents i} {}
        error {vwait -notimerevents -timeout 5 x} {timer events disabled with timeout specified} {TCL EVENT NO_TIME}
    }
    option -nowindowevents {
        type flag
        tcl 9.1
        summary {Holds back the events of windows, of which ztcl has none.}
        description {Tk has events of windows. ztcl has none, so the option changes nothing but the check of the four `-no` options.}
        example {vwait -nowindowevents -timeout 5 nosuch} -1
        noerrors {A flag.}
    }
    option -readable {
        value CHANNEL
        type channel
        tcl 9.1
        summary {Waits until CHANNEL can read.}
        description {The wait has an event when CHANNEL has data to read or is at its end. The channel needs no `fileevent` handler.}
        example {lassign [chan pipe] r w; puts $w x; flush $w; lindex [vwait -extended -readable $r] 0} readable
        error {vwait -readable nosuch x} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL nosuch}
    }
    option -timeout {
        value MS
        type integer
        tcl 9.1
        summary {Ends the wait after MS milliseconds, or with no limit for 0.}
        description {The result is the count of milliseconds left, or -1 when the time ran out. The value is a C `int` of Tcl, so a value above 2147483647 wraps to a negative one.}
        example {vwait -timeout 10 nosuch} -1
        example {after 5 {set ::t 1}; expr {[vwait -timeout 1000 t] > 0}} 1
        error {vwait -timeout -1 x} {timeout must be positive} {TCL EVENT NEGTIME}
        error {vwait -timeout 1.5 x} {expected integer but got "1.5"} {TCL VALUE NUMBER}
    }
    option -variable {
        value NAME
        type {variable name}
        tcl 9.1
        summary {Waits for a variable, as a VARNAME does, also one whose name starts with a hyphen.}
        description {The same as a VARNAME after the options. It is for a name that would be read as an option.}
        example {after 5 {set ::-x 1}; vwait -extended -variable -x} {variable -x}
        noerrors {Each name is valid.}
    }
    option -writable {
        value CHANNEL
        type channel
        tcl 9.1
        summary {Waits until CHANNEL can write.}
        description {The wait has an event when CHANNEL can take more output.}
        example {vwait -extended -writable stdout} {writable stdout}
        error {vwait -writable nosuch x} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL nosuch}
    }
    option -- {
        type flag
        tcl 9.1
        summary {Ends the options: the next words are names.}
        description {The words after `--` are names of variables, also a word that starts with a hyphen.}
        example {after 5 {set ::-all 1}; vwait -- -all} {}
        error {vwait -bogus x} {bad option "-bogus": must be -all, -extended, -nofileevents, -noidleevents, -notimerevents, -nowindowevents, -readable, -timeout, -variable, -writable, or --} {TCL LOOKUP INDEX option -bogus}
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
    error {vwait a b} {wrong # args: should be "vwait name"} {TCL WRONGARGS} -tcl 8.6
    error {vwait -timeout 5 x} {wrong # args: should be "vwait name"} {TCL WRONGARGS} -tcl 8.6
}
