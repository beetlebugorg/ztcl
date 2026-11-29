# The command reference: trace. The format is in
# docs/dev/reference-format.md.

command trace {
    area variables
    since 1.0.0-beta.1
    synopsis {trace SUBCOMMAND ?ARG ...?}
    summary {Runs a command when a variable is read, written, or unset, or when a command is renamed, deleted, or run.}
    description {
        A trace is a command prefix that runs at an event of a variable or a command. `trace add` puts a trace on a name, `trace remove` removes it, and `trace info` lists the traces of a name. There are three types of trace:

        - `variable`: a read, a write, or an unset of a variable, or an `array` command on it;
        - `command`: a rename or a delete of a command;
        - `execution`: a call of a command, before it runs and after it ends.

        Each trace gets more words after its command prefix, as each subcommand page says. With more than one trace on a name, the one added last runs first. Tcl 8.6 also has the old forms `trace variable`, `trace vdelete`, and `trace vinfo`.

        The first argument names the subcommand, and a unique prefix of its name is enough.
    }
    returns {The result of the subcommand.}
    see {set unset rename proc array}
    release {Tcl 8.6 has the old subcommands `variable`, `vdelete`, and `vinfo`, and Tcl 9.1 has no such subcommands.}
    difference {`enterstep` and `leavestep` traces are accepted and listed by `trace info`, and they never run. In Tcl they run for each command in the body of a proc.}
    example {
        set log {}
        set v 0
        trace add variable v write {apply {{n e op} {lappend ::log $op}}}
        set v 1
        set log
    } write
    example {trace info variable v} {{write {apply {{n e op} {lappend ::log $op}}}}}
    example {
        set log {}
        trace add variable m {write} {apply {{n e op} {lappend ::log a}}}
        trace add variable m {write} {apply {{n e op} {lappend ::log b}}}
        set m 1
        set log
    } {b a} -note {The trace added last runs first.}
    error {trace} {wrong # args: should be "trace option ?arg ...?"} {TCL WRONGARGS}
    error {trace bogus} {bad option "bogus": must be add, info, or remove} {TCL LOOKUP INDEX option bogus} -tcl 9.1
    error {trace bogus} {bad option "bogus": must be add, info, remove, variable, vdelete, or vinfo} {TCL LOOKUP INDEX option} -tcl 8.6

    subcommand add {
        synopsis {trace add TYPE NAME OPS PREFIX}
        summary {Puts a trace on a variable or a command.}
        description {
            Puts a trace of the type TYPE on NAME. OPS is a list of the events, at least one, and PREFIX is the command prefix that runs at each of them.

            For `variable`, NAME is a variable, an array, or an element, and need not exist. OPS has `read`, `write`, `unset`, and `array`. PREFIX gets three more words: the name of the variable as the code used it, the key of the element or an empty string, and the op. A trace of an array runs for each element, with the key. A write trace runs after the write, and a read trace runs before the read, so each can set the variable with `upvar` to change the value that the code sees. An error of a read or a write trace is the error of the read or the write, with the message `can't read "NAME": MESSAGE` or `can't set "NAME": MESSAGE`. An unset trace runs after the variable is gone, and its error is not passed on.

            For `command`, NAME must be a command. OPS has `rename` and `delete`. PREFIX gets three more words: the full old name, the full new name or an empty string for a delete, and the op.

            For `execution`, NAME must be a command. OPS has `enter`, `leave`, `enterstep`, and `leavestep`. An `enter` trace gets the command with its words, as a list, and `enter`. A `leave` trace gets the command, the return code, the result, and `leave`.
        }
        returns {An empty string.}
        see {{trace remove} {trace info}}
        argument TYPE {
            type word
            summary {The type of the trace: `variable`, `command`, or `execution`.}
            choice variable {A trace of a variable.}
            choice command {A trace of a rename or a delete of a command.}
            choice execution {A trace of the calls of a command.}
        }
        argument NAME {
            type {variable or command name}
            summary {The variable or the command.}
        }
        argument OPS {
            type list
            summary {The events of the trace, at least one.}
            choice read {variable: before a read.}
            choice write {variable: after a write.}
            choice unset {variable: after an unset.}
            choice array {variable: at an `array` command on the variable.}
            choice rename {command: after a rename.}
            choice delete {command: at a delete.}
            choice enter {execution: before the call.}
            choice leave {execution: after the call.}
            choice enterstep {execution: accepted, and does not run in ztcl.}
            choice leavestep {execution: accepted, and does not run in ztcl.}
        }
        argument PREFIX {
            type {command prefix}
            summary {The command to run, with more words for the event.}
        }
        example {
            set log {}
            trace add variable w {read write unset} {apply {{n e op} {lappend ::log [list $n $e $op]}}}
            set w 1; set w; unset w
            set log
        } {{w {} write} {w {} read} {w {} unset}}
        example {
            set log {}
            array set ar {}
            trace add variable ar write {apply {{n e op} {lappend ::log [list $n $e $op]}}}
            set ar(k) 1
            set log
        } {{ar k write}}
        example {
            trace add variable t1 write {apply {{n e op} {upvar 1 $n x; set x [string toupper $x]}}}
            set t1 abc
        } ABC -note {The write trace changes the value.}
        example {
            set log {}
            proc tc {} {}
            trace add command tc {rename delete} {apply {{old new op} {lappend ::log [list $old $new $op]}}}
            rename tc tc2; rename tc2 {}
            set log
        } {{::tc ::tc2 rename} {::tc2 {} delete}}
        example {
            set log {}
            proc te {a} {return [expr {$a * 2}]}
            trace add execution te {enter leave} {apply {{args} {lappend ::log $args}}}
            te 4
            set log
        } {{{te 4} enter} {{te 4} 0 8 leave}}
        error {trace add variable v} {wrong # args: should be "trace add variable name opList command"} {TCL WRONGARGS}
        error {trace add bogus x {} y} {bad option "bogus": must be execution, command, or variable} {TCL LOOKUP INDEX option}
        error {trace add variable v {} {cmd}} {bad operation list "": must be one or more of array, read, unset, or write} NONE
        error {trace add variable v {bogus} {cmd}} {bad operation "bogus": must be array, read, unset, or write} {TCL LOOKUP INDEX operation}
        error {trace add command nosuchcmd delete x} {unknown command "nosuchcmd"} {TCL LOOKUP COMMAND nosuchcmd}
        error {trace add command set bogus x} {bad operation "bogus": must be delete or rename} {TCL LOOKUP INDEX operation}
        error {trace add execution set bogus x} {bad operation "bogus": must be enter, leave, enterstep, or leavestep} {TCL LOOKUP INDEX operation}
        error {trace add variable rd read {apply {{n e op} {error denied}}}; set rd 1; set rd} {can't read "rd": denied} NONE
    }

    subcommand remove {
        synopsis {trace remove TYPE NAME OPS PREFIX}
        summary {Removes a trace of a variable or a command.}
        description {Removes the trace of NAME that has the same OPS and the same PREFIX as a call of `trace add`. A trace that does not match is not an error, and the traces stay as they are. For `command` and `execution`, NAME must be a command.}
        returns {An empty string.}
        see {{trace add} {trace info}}
        argument TYPE {
            type word
            summary {The type of the trace: `variable`, `command`, or `execution`.}
        }
        argument NAME {
            type {variable or command name}
            summary {The variable or the command.}
        }
        argument OPS {
            type list
            summary {The events of the trace, as in `trace add`.}
        }
        argument PREFIX {
            type {command prefix}
            summary {The command prefix of the trace, as in `trace add`.}
        }
        example {
            set v 0
            trace add variable v write {apply {{n e op} {lappend ::log $op}}}
            trace remove variable v write {apply {{n e op} {lappend ::log $op}}}
            trace info variable v
        } {}
        example {trace remove variable v write nothere} {} -note {No trace matches: no error.}
        example {
            proc tc {} {}
            trace add command tc delete {list}
            trace remove command tc delete {list}
            trace info command tc
        } {}
        error {trace remove variable v} {wrong # args: should be "trace remove variable name opList command"} {TCL WRONGARGS}
        error {trace remove command nosuch delete x} {unknown command "nosuch"} {TCL LOOKUP COMMAND nosuch}
        error {trace remove bogus x y z} {bad option "bogus": must be execution, command, or variable} {TCL LOOKUP INDEX option}
    }

    subcommand info {
        synopsis {trace info TYPE NAME}
        summary {Lists the traces of a variable or a command.}
        description {Gives a list with one element for each trace of NAME of the type TYPE, the trace added last first. Each element is a list of two: the list of OPS and the PREFIX. A variable with no trace, or that does not exist, gives an empty list. For `command` and `execution`, NAME must be a command.}
        returns {A list of pairs of OPS and PREFIX.}
        see {{trace add} {trace remove}}
        argument TYPE {
            type word
            summary {The type of the trace: `variable`, `command`, or `execution`.}
        }
        argument NAME {
            type {variable or command name}
            summary {The variable or the command.}
        }
        example {
            trace add variable x7 {read write} list
            trace info variable x7
        } {{{read write} list}}
        example {
            trace add variable o1 write {list a}
            trace add variable o1 write {list b}
            trace info variable o1
        } {{write {list b}} {write {list a}}} -note {The trace added last is first.}
        example {trace info variable nosuch} {}
        example {
            proc tc {} {}
            trace add command tc delete {list}
            trace info command tc
        } {{delete list}}
        example {
            proc te {} {}
            trace add execution te enter {list}
            trace info execution te
        } {{enter list}}
        error {trace info variable} {wrong # args: should be "trace info variable name"} {TCL WRONGARGS}
        error {trace info bogus x} {bad option "bogus": must be execution, command, or variable} {TCL LOOKUP INDEX option}
        error {trace info execution nosuch} {unknown command "nosuch"} {TCL LOOKUP COMMAND nosuch}
    }

    subcommand variable {
        synopsis {trace variable NAME OPS PREFIX}
        tcl 8.6
        summary {Puts a trace on a variable: the old form of trace add variable.}
        description {
            The old form of `trace add variable`, in Tcl 8.6 only. OPS is a string of letters: `r` for read, `w` for write, `u` for unset, and `a` for array. PREFIX gets three more words: the name, the key or an empty string, and the op as its letter.

            A trace of this form is in the list of `trace info variable`, and `trace remove variable` can remove it.
        }
        returns {An empty string.}
        see {{trace add} {trace vdelete} {trace vinfo}}
        argument NAME {
            type {variable name}
            summary {The variable.}
        }
        argument OPS {
            type string
            summary {The letters of the events: one or more of `r`, `w`, `u`, and `a`.}
        }
        argument PREFIX {
            type {command prefix}
            summary {The command to run.}
        }
        example {
            set log {}
            trace variable old w {apply {{n e op} {lappend ::log [list $n $e $op]}}}
            set old 1
            set log
        } {{old {} w}}
        example {
            set log {}
            trace variable old2 rwu {apply {{n e op} {lappend ::log $op}}}
            set old2 1; set old2; unset old2
            set log
        } {w r u}
        example {
            trace variable x8 r list
            trace info variable x8
        } {{read list}}
        error {trace variable old} {wrong # args: should be "trace variable name ops command"} {TCL WRONGARGS}
        error {trace variable old x cmd} {bad operations "x": should be one or more of rwua} NONE
    }

    subcommand vdelete {
        synopsis {trace vdelete NAME OPS PREFIX}
        tcl 8.6
        summary {Removes a trace of a variable: the old form of trace remove variable.}
        description {The old form of `trace remove variable`, in Tcl 8.6 only. OPS is a string of letters, as for `trace variable`. A trace that does not match is not an error.}
        returns {An empty string.}
        see {{trace variable} {trace remove}}
        argument NAME {
            type {variable name}
            summary {The variable.}
        }
        argument OPS {
            type string
            summary {The letters of the events, as in `trace variable`.}
        }
        argument PREFIX {
            type {command prefix}
            summary {The command prefix of the trace.}
        }
        example {
            trace variable old w list
            trace vdelete old w list
            trace vinfo old
        } {}
        example {trace vdelete nosuch w x} {}
        error {trace vdelete old w} {wrong # args: should be "trace vdelete name ops command"} {TCL WRONGARGS}
    }

    subcommand vinfo {
        synopsis {trace vinfo NAME}
        tcl 8.6
        summary {Lists the traces of a variable: the old form of trace info variable.}
        description {The old form of `trace info variable`, in Tcl 8.6 only. Each element is a pair of the OPS letters and the PREFIX. It lists only the traces of `trace variable`.}
        returns {A list of pairs of OPS letters and PREFIX.}
        see {{trace variable} {trace info}}
        difference {A trace of `trace add variable` is not in the list. Tcl 8.6 lists it too, with letters for its OPS.}
        argument NAME {
            type {variable name}
            summary {The variable.}
        }
        example {
            trace variable old w {apply {{n e op} {}}}
            trace vinfo old
        } {{w {apply {{n e op} {}}}}}
        example {trace vinfo nosuch} {}
        error {trace vinfo} {wrong # args: should be "trace vinfo name"} {TCL WRONGARGS}
    }
}
