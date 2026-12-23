# The command reference: after. The format is in
# docs/dev/reference-format.md.

command after {
    area time
    since 1.0.0-beta.1
    capability event
    flags {--allow event}
    synopsis {after MS}
    synopsis {after MS SCRIPT ?SCRIPT ...?}
    synopsis {after cancel ID}
    synopsis {after cancel SCRIPT ?SCRIPT ...?}
    synopsis {after idle SCRIPT ?SCRIPT ...?}
    synopsis {after info ?ID?}
    summary {Runs a script later from the event loop, or waits a time.}
    description {
        With MS and a script, `after` puts the script in the event loop to run after MS milliseconds, and gives an ID such as `after#0`. The words of SCRIPT join with spaces into one script, as for `concat`. The script runs at the top level when the loop runs, in `vwait` or `update`. The `ztcl` program does not run the loop at the end of its script, as tclsh does not. Build a script with values in it with `list`, so that each value stays one word.

        With MS and no script, `after` waits MS milliseconds and then returns. A negative MS or 0 does not wait. MS is an integer: `1.5` is an error.

        The subcommands `cancel`, `idle`, and `info` remove a script, put a script in the idle queue, and list the scripts that wait. Timers of the same time run in the order of their `after`, and the scripts of `after idle` run when the loop has no other work.

        A new interpreter has no `after`: the host turns on the capability `event`. The time comes from the host. In the shell of the site, the loop runs on a virtual clock, so a wait ends at once. An error of a script of the loop goes to the handler of `interp bgerror`, by default [`tcl::Bgerror`](cmd:tcl::Bgerror).
    }
    returns {The ID of the new timer with a script, or an empty string for a wait.}
    see {vwait update fileevent tcl::Bgerror clock}
    argument MS {
        type integer
        summary {The time in milliseconds, 0 or less for no wait.}
    }
    argument SCRIPT {
        type script
        optional
        repeats
        summary {The script to run, in words that join with spaces.}
    }
    example {after 10 {set ::done 1}; vwait done; set done} 1
    example {string match after#* [after 100 {set x 1}]} 1
    example {after 10; set waited yes} yes -note {With no script, after waits and then returns.}
    example {
        set ::log {}
        after 200 lappend ::log second
        after 100 lappend ::log first
        after idle lappend ::log idle
        after 300 {set ::done 1}
        vwait ::done
        set ::log
    } {idle first second}
    example {after 10 [list set ::msg "hi there"]; vwait msg; set msg} {hi there} -note {list keeps the value one word.}
    example {
        proc tick {n} {
            lappend ::ticks $n
            if {$n < 3} { after 1 [list tick [incr n]] } else { set ::stop 1 }
        }
        tick 1
        vwait stop
        set ticks
    } {1 2 3}
    error {after nope} {bad argument "nope": must be cancel, idle, info, or an integer} {TCL LOOKUP INDEX argument nope}
    error {after 1.5} {bad argument "1.5": must be cancel, idle, info, or an integer} {TCL LOOKUP INDEX argument 1.5}
    error {after} {wrong # args: should be "after option ?arg ...?"} {TCL WRONGARGS}

    subcommand cancel {
        synopsis {after cancel ID}
        synopsis {after cancel SCRIPT ?SCRIPT ...?}
        summary {Removes a script of after from the event loop.}
        description {
            Removes the timer or the idle script with the ID, so that it does not run. With a script in place of an ID, the words join with spaces as for `after`, and `cancel` removes the first waiting script with that text.

            An ID or a script that no timer has is not an error: `cancel` gives an empty string. A script that ran is gone, so a second `cancel` of it has no effect.
        }
        returns {An empty string.}
        see {{after info} {after idle}}
        argument ID {
            type {after ID}
            summary {The ID that `after` or `after idle` gave.}
        }
        argument SCRIPT {
            type script
            repeats
            summary {The text of the script to remove.}
        }
        example {set id [after 100 {set x 1}]; after cancel $id; after info} {}
        example {after 100 set y 2; after cancel set y 2; after info} {} -note {The words join with spaces, as for after.}
        example {set id [after idle {set ::q 1}]; after cancel $id; update; info exists q} 0
        example {after cancel after#999} {} -note {An ID that no timer has is not an error.}
        error {after cancel} {wrong # args: should be "after cancel id|command"} {TCL WRONGARGS} -tcl 8.6
        error {after cancel} {wrong # args: should be "after cancel id|script ?script?"} {TCL WRONGARGS} -tcl 9.1
        error {after ca} {wrong # args: should be "after cancel id|command"} {TCL WRONGARGS} -note {A unique prefix of cancel is cancel.} -tcl 8.6
        error {after ca} {wrong # args: should be "after cancel id|script ?script?"} {TCL WRONGARGS} -note {A unique prefix of cancel is cancel.} -tcl 9.1
    }

    subcommand idle {
        synopsis {after idle SCRIPT ?SCRIPT ...?}
        summary {Runs a script when the event loop has no other work.}
        description {
            Puts the script in the idle queue of the event loop, and gives its ID. The words of SCRIPT join with spaces, as for `after`. The idle scripts run in the order of their `after idle`, when the loop has no timer and no channel event that is ready. `update idletasks` runs only these scripts.

            An idle script runs one time. An idle script that an idle script adds runs in the same pass: `update idletasks` runs both.
        }
        returns {The ID of the idle script, such as `after#3`.}
        see {{after cancel} update}
        argument SCRIPT {
            type script
            repeats
            summary {The script to run, in words that join with spaces.}
        }
        example {after idle {set ::z 3}; update idletasks; set z} 3
        example {set i [after idle {set ::z 4}]; after info $i} {{set ::z 4} idle}
        example {
            set ::log {}
            after 0 lappend ::log timer
            after idle {lappend ::log idle; set ::done 1}
            vwait ::done
            set ::log
        } {timer idle} -note {A timer of 0 ms is ready at once, so it runs before the idle script.}
        error {after idle} {wrong # args: should be "after idle script ?script ...?"} {TCL WRONGARGS}
    }

    subcommand info {
        synopsis {after info ?ID?}
        summary {Lists the scripts of after that wait, or gives the script of one ID.}
        description {
            With no ID, gives a list of the ID of each timer and each idle script that has not run. With an ID, gives a list of two elements: the script, and `timer` for a script of `after MS` or `idle` for a script of `after idle`.

            An ID that ran, that `cancel` removed, or that never was is an error.
        }
        returns {A list of IDs, or a list of a script and its kind.}
        see {{after cancel}}
        argument ID {
            type {after ID}
            optional
            summary {The ID that `after` or `after idle` gave.}
        }
        example {after info [after 100 {set x 1}]} {{set x 1} timer}
        example {after info [after idle {}]} {{} idle}
        example {foreach a [after info] {after cancel $a}; after info} {}
        example {after 100 a; after 200 b; llength [after info]} 2
        error {after info nope} {event "nope" doesn't exist} {TCL LOOKUP EVENT nope}
        error {after info a b} {wrong # args: should be "after info ?id?"} {TCL WRONGARGS}
    }
}
