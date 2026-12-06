# The command reference: history. The format is in
# docs/dev/reference-format.md.

command history {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package}
    synopsis {history ?SUBCOMMAND? ?ARG ...?}
    summary {Keeps a numbered list of commands, the events, and gives, changes, and runs them again.}
    description {
        Keeps a list of commands with a number for each one, as the history of Tcl does. Each command of the list is an event. A script adds an event with `history add`, reads one with `history event`, and runs one again with `history redo`. `history` with no subcommand is `history info`.

        The list keeps the last 20 events, or the count of `history keep`. The first event has the number 1, and `history clear` starts the count again.

        An EVENT argument names one event in one of three forms:

        - a positive integer: the number of the event;
        - 0 or a negative integer: a count back from the newest event, so `0` is the newest event and `-1` the one before it;
        - any other text: an event before the newest one that starts with the text or matches it with the rules of `string match`, from the newest back, so `s` and `*b*` are patterns.

        As in an interactive shell, the newest event is taken as the command that runs now. So with no EVENT, `history event` and `history redo` take the event before it, and a pattern does not look at it.

        An event older than the count of `history keep` gives the error `event "N" is too far in the past`, an event after the newest gives `event "N" hasn't occurred yet`, and a pattern that matches no event gives `no event matches "TEXT"`. These errors have the `-errorcode` `NONE`.

        The command is a script of the Tcl library, and it exists only with the capability `package`. A subcommand can have a short form, a prefix of its name.
    }
    returns {The result of the subcommand.}
    see {{history add} {history redo} info}
    example {history add {set a 1}; history nextid} 2
    example {history add {set b 2}; history} "     1  set a 1\n     2  set b 2"
    example {history event 0} {set b 2}
    example {history event -1} {set a 1}
    example {history ad {set c 3}; history nextid} 4 -note {`ad` is a prefix of `add`.}
    error {history bogus} {unknown or ambiguous subcommand "bogus": must be add, change, clear, event, info, keep, nextid, or redo} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand add {
        synopsis {history add COMMAND ?exec?}
        summary {Adds a command to the history list, and runs it with exec.}
        description {
            Adds COMMAND to the list as a new event with the next number. With the word `exec`, or a prefix of it, after COMMAND, it also runs COMMAND at the global level and gives its result. Another word after COMMAND is an error. A COMMAND of only spaces adds no event.

            An event can have more than one line.
        }
        returns {The result of COMMAND with `exec`, else an empty string.}
        see {{history redo} {history event}}
        argument COMMAND {
            type script
            summary {The command to add.}
        }
        example {history add {set a 1}} {}
        example {history add {set b 2} exec} 2
        example {set b} 2
        example {history nextid} 3
        example {history add {   }; history nextid} 3 -note {A COMMAND of only spaces adds no event.}
        error {history add {set c 1} run} {bad argument "run": should be "exec"} NONE
        error {history add} {wrong # args: should be "::tcl::history add event ?exec?"} {TCL WRONGARGS}
        error {history add nosuch exec} {invalid command name "nosuch"} {TCL LOOKUP COMMAND nosuch}
    }

    subcommand change {
        synopsis {history change NEWVALUE ?EVENT?}
        summary {Replaces the text of an event.}
        description {Replaces the command of EVENT with NEWVALUE. The number of the event stays. With no EVENT, it changes the newest event.}
        returns {NEWVALUE.}
        see {{history event} {history add}}
        argument NEWVALUE {
            type script
            summary {The new command of the event.}
        }
        argument EVENT {
            type event
            optional
            default 0
            summary {The event to change.}
        }
        example {history add {set a 1}; history add {set b 2}; history change {set b 3}} {set b 3}
        example {history event 2} {set b 3}
        example {history change {set a 9} -1; history event 1} {set a 9}
        error {history change x 99} {event "99" hasn't occurred yet} NONE
        error {history change x -30} {event "-30" is too far in the past} NONE
    }

    subcommand clear {
        synopsis {history clear}
        summary {Removes each event from the history list.}
        description {Removes each event, and the next event has the number 1 again. The count of `history keep` stays.}
        returns {An empty string.}
        see {{history keep} {history nextid}}
        example {history add {set a 1}; history clear; history info} {}
        example {history nextid} 1
        error {history clear all} {wrong # args: should be "::tcl::history clear"} {TCL WRONGARGS}
    }

    subcommand event {
        synopsis {history event ?EVENT?}
        summary {Gives the text of an event.}
        description {Gives the command of EVENT, or of the event before the newest with no EVENT. It does not run the command.}
        returns {The command of the event.}
        see {{history redo} {history info}}
        argument EVENT {
            type event
            optional
            default -1
            summary {The event: a number, a count back from the newest event, or a pattern.}
        }
        example {history add {set b 2}; history add {puts hi}; history event} {set b 2}
        example {history event 0} {puts hi}
        example {history event 1} {set b 2}
        example {history event s} {set b 2}
        example {history event {*b*}} {set b 2}
        error {history event 9} {event "9" hasn't occurred yet} NONE
        error {history event p} {no event matches "p"} NONE -note {A pattern does not look at the newest event.}
        error {history event zz} {no event matches "zz"} NONE
    }

    subcommand info {
        synopsis {history info ?COUNT?}
        synopsis {history}
        summary {Gives the events of the history list as text, one line each.}
        description {
            Gives each event, or the last COUNT events, from the oldest to the newest. A line has the number of the event, right-aligned in six characters, two spaces, and the command. The lines go with a newline between them, and an event with more than one line has a tab at the start of each line after its first. A COUNT of 0 or less gives an empty string, and COUNT is 20 or the count of `history keep` with no COUNT.

            `history` with no subcommand is the same as `history info`.
        }
        returns {The lines of the events.}
        see {{history event}}
        argument COUNT {
            type integer
            optional
            summary {The count of events, from the last one back.}
        }
        example {history add {set a 1}; history add {set b 2}; history info} "     1  set a 1\n     2  set b 2"
        example {history info 1} "     2  set b 2"
        example {history info 0} {}
        example {history add "a\nb"; history info 1} "     3  a\n\tb"
        error {history info a} {bad integer "a"} NONE
    }

    subcommand keep {
        synopsis {history keep ?COUNT?}
        summary {Reads or sets the count of events that the history list keeps.}
        description {With no COUNT, gives the count of events that the list keeps, 20 at the start. With COUNT, sets it, and the list drops its oldest events past that count. A COUNT of 0 keeps no event. COUNT is an integer of 0 or more.}
        returns {The count with no COUNT, else an empty string.}
        see {{history info} {history clear}}
        argument COUNT {
            type integer
            optional
            summary {The new count of events.}
        }
        example {history keep} 20
        example {history keep 2; history add a; history add b; history add c; history info} "     2  b\n     3  c"
        example {history keep} 2
        error {history keep -3} {illegal keep count "-3"} NONE
        error {history keep many} {illegal keep count "many"} NONE
    }

    subcommand nextid {
        synopsis {history nextid}
        summary {Gives the number of the next event.}
        description {Gives the number that the next `history add` gives its event: 1 for an empty list.}
        returns {A positive integer.}
        see {{history add}}
        example {history nextid} 1
        example {history add {set a 1}; history nextid} 2
        error {history nextid 1} {wrong # args: should be "::tcl::history nextid"} {TCL WRONGARGS}
    }

    subcommand redo {
        synopsis {history redo ?EVENT?}
        summary {Runs an event again and gives its result.}
        description {Runs the command of EVENT at the global level, and gives its result. As in an interactive shell, the newest event is the command `history redo` itself: with no EVENT the command runs the event before it, and it puts the command that it runs in the place of the newest event. An error of the command is an error of `history redo`. It adds no event.}
        returns {The result of the command.}
        see {{history event} {history add}}
        argument EVENT {
            type event
            optional
            default -1
            summary {The event to run.}
        }
        example {set n 0; history add {incr n}; history add {history redo} exec} 1
        example {history event 0} {incr n}
        example {history add {history redo i} exec} 2
        example {history nextid} 4
        error {history redo 99} {event "99" hasn't occurred yet} NONE
        error {history redo 0} {cannot redo the current event} NONE
        error {history add {expr 1/0}; history add {history redo} exec} {divide by zero} {ARITH DIVZERO {divide by zero}}
    }
}
