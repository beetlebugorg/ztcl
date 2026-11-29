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
        - a negative integer: a count back from the last event, so `-1` is the last event and `-2` the one before it;
        - any other text: the last event that starts with it, with the rules of `string match`, so `s` and `*b*` are patterns.

        An event that is too old or that does not exist gives the error `event "N" is too far in the past`, and a pattern that matches no event gives `no event matches "TEXT"`. Each error of the command has the `-errorcode` `NONE`.

        The command is a script of the Tcl library, and it exists only with the capability `package`. A subcommand has no short form.
    }
    returns {The result of the subcommand.}
    see {{history add} {history redo} info}
    example {history add {set a 1}; history nextid} 2
    example {history add {set b 2}; history} "     1\tset a 1\n     2\tset b 2"
    example {history event -1} {set b 2}
    error {history bogus} {unknown or ambiguous subcommand "bogus": must be add, change, clear, event, info, keep, nextid, or redo} NONE
    error {history ad x} {unknown or ambiguous subcommand "ad": must be add, change, clear, event, info, keep, nextid, or redo} NONE -note {A subcommand has no short form.}

    subcommand add {
        synopsis {history add COMMAND ?exec?}
        summary {Adds a command to the history list, and runs it with exec.}
        description {
            Adds COMMAND to the list as a new event with the next number. With the word `exec` after COMMAND, it also runs COMMAND at the global level and gives its result. With another word after COMMAND, it adds the event and does not run it. With no COMMAND, it adds no event.

            An event can have more than one line.
        }
        returns {The result of COMMAND with `exec`, else an empty string.}
        see {{history redo} {history event}}
        argument COMMAND {
            type script
            optional
            summary {The command to add.}
        }
        example {history add {set a 1}} {}
        example {history add {set b 2} exec} 2
        example {set b} 2
        example {history nextid} 3
        example {history add; history nextid} 3 -note {With no COMMAND, the list does not change.}
        error {history add nosuch exec} {invalid command name "nosuch"} {TCL LOOKUP COMMAND nosuch}
    }

    subcommand change {
        synopsis {history change NEWVALUE ?EVENT?}
        summary {Replaces the text of an event.}
        description {Replaces the command of EVENT with NEWVALUE. The number of the event stays. With no EVENT the event is 0, and in a script that is the error `event "0" is too far in the past`, so a script names the event.}
        returns {An empty string.}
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
        example {history add {set a 1}; history add {set b 2}; history change {set b 3} -1} {}
        example {history event 2} {set b 3}
        example {history change {set a 9} 1; history event 1} {set a 9}
        error {history change {set q 1}} {event "0" is too far in the past} NONE
        error {history change x 99} {event "99" is too far in the past} NONE
    }

    subcommand clear {
        synopsis {history clear}
        summary {Removes each event from the history list.}
        description {Removes each event, and the next event has the number 1 again. The count of `history keep` stays. Words after `clear` are not checked.}
        returns {An empty string.}
        see {{history keep} {history nextid}}
        example {history add {set a 1}; history clear; history info} {}
        example {history nextid} 1
        noerrors {The command checks no word.}
    }

    subcommand event {
        synopsis {history event ?EVENT?}
        summary {Gives the text of an event.}
        description {Gives the command of EVENT, or of the last event with no EVENT. It does not run the command.}
        returns {The command of the event.}
        see {{history redo} {history info}}
        argument EVENT {
            type event
            optional
            default -1
            summary {The event: a number, a negative count from the last event, or a pattern.}
        }
        example {history add {set b 2}; history add {puts hi}; history event} {puts hi}
        example {history event 1} {set b 2}
        example {history event -2} {set b 2}
        example {history event p} {puts hi}
        example {history event {*b*}} {set b 2}
        error {history event 9} {event "9" is too far in the past} NONE
        error {history event zz} {no event matches "zz"} NONE
    }

    subcommand info {
        synopsis {history info ?COUNT?}
        synopsis {history}
        summary {Gives the events of the history list as text, one line each.}
        description {
            Gives each event, or the last COUNT events, from the oldest to the newest. A line has the number of the event, right-aligned in six characters, a tab, and the command. The lines go with a newline between them, and an event with more than one line has a tab at the start of each line after its first. A COUNT of 0 or less gives an empty string.

            `history` with no subcommand is the same as `history info`.
        }
        returns {The lines of the events.}
        see {{history event}}
        argument COUNT {
            type integer
            optional
            summary {The count of events, from the last one back.}
        }
        example {history add {set a 1}; history add {set b 2}; history info} "     1\tset a 1\n     2\tset b 2"
        example {history info 1} "     2\tset b 2"
        example {history info 0} {}
        example {history add "a\nb"; history info 1} "     3\ta\n\tb"
        error {history info a} {cannot use non-numeric string "a" as left operand of "-"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {history info a} {can't use non-numeric string as operand of "-"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        release {A COUNT that is not a number gives an error of `expr`, and the message differs between Tcl 8.6 and Tcl 9.1.}
    }

    subcommand keep {
        synopsis {history keep ?COUNT?}
        summary {Reads or sets the count of events that the history list keeps.}
        description {With no COUNT, gives the count of events that the list keeps, 20 at the start. With COUNT, sets it, and at the next `history add` the list drops its oldest events past that count. A COUNT of 0 keeps no event. A COUNT that is not an integer is kept as it is, with no error.}
        returns {The count with no COUNT, else an empty string.}
        see {{history info} {history clear}}
        argument COUNT {
            type integer
            optional
            summary {The new count of events.}
        }
        example {history keep} 20
        example {history keep 2; history add a; history add b; history add c; history info} "     2\tb\n     3\tc"
        example {history keep} 2
        noerrors {The command does not check COUNT.}
    }

    subcommand nextid {
        synopsis {history nextid}
        summary {Gives the number of the next event.}
        description {Gives the number that the next `history add` gives its event: 1 for an empty list. Words after `nextid` are not checked.}
        returns {A positive integer.}
        see {{history add}}
        example {history nextid} 1
        example {history add {set a 1}; history nextid} 2
        noerrors {The command checks no word.}
    }

    subcommand redo {
        synopsis {history redo ?EVENT?}
        summary {Runs an event again and gives its result.}
        description {Runs the command of EVENT, or of the last event with no EVENT, at the global level, and gives its result. An error of the command is an error of `history redo`. It adds no event.}
        returns {The result of the command.}
        see {{history event} {history add}}
        argument EVENT {
            type event
            optional
            default -1
            summary {The event to run.}
        }
        example {history add {incr n}; set n 0; history redo} 1
        example {history redo 1} 2
        example {history redo i} 3
        example {history nextid} 2
        error {history redo 99} {event "99" is too far in the past} NONE
        error {history add {expr 1/0}; history redo} {divide by zero} {ARITH DIVZERO {divide by zero}}
    }
}
