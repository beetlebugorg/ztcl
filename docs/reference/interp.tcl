# The command reference: interp. The format is in
# docs/dev/reference-format.md.

command interp {
    area interps
    since 1.0.0-beta.1
    capability interp
    flags {--allow interp}
    synopsis {interp SUBCOMMAND ?ARG ...?}
    summary {Makes child interpreters, runs scripts in them, and links them to the parent with aliases.}
    description {
        Makes and runs child interpreters. A child has its own commands, variables, and procs, and a script in it cannot see the variables of its parent. A child never has more capabilities than its parent. An alias is a command of a child that runs a command of the parent, and it is the way to give a child one exact power.

        The command exists only with the capability `interp`. A child of an interpreter with `interp` also has `interp`, and a safe child has the commands of the safe interpreter of Tcl, as far as the capabilities of its parent allow.

        A path names an interpreter from the current one. It is a list of names: `{}` is the current interpreter, `a` is its child `a`, and `{a b}` is the child `b` of `a`. A path never names a parent.

        A child counts in the compute limit and the memory limit of its parent. A child that reaches the compute limit stops the whole run, and a `catch` in the parent does not stop that error. The nesting limit of a child is the one of its parent or lower: see `interp recursionlimit`.

        A unique prefix of a subcommand is the subcommand: `interp cr` is `interp create`.
    }
    returns {The result of the subcommand.}
    see {{interp create} {interp eval} {interp alias} safe::interpCreate thread}
    difference {The command limit of `interp limit` counts compute units in place of commands, so its counts differ from the counts of Tcl: see [Limits](limits/).}
    example {set c [interp create]; interp eval $c {expr {6 * 7}}} 42
    example {interp alias $c double {} apply {{x} {expr {$x * 2}}}; interp eval $c {double 4}} 8
    example {interp eval $c {set secret 1}; info exists secret} 0 -note {The variables of a child are its own.}
    example {interp children} interp0
    example {interp cr box} box -note {A unique prefix of a subcommand is the subcommand.}
    error {interp bogus} {bad option "bogus": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, slaves, share, target, or transfer} {TCL LOOKUP INDEX option bogus} -tcl 8.6
    error {interp bogus} {bad option "bogus": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, set, share, target, or transfer} {TCL LOOKUP INDEX option bogus} -tcl 9.1
    error {interp c} {ambiguous option "c": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, slaves, share, target, or transfer} {TCL LOOKUP INDEX option c} -note {The prefix c is the start of more than one subcommand.} -tcl 8.6
    error {interp c} {ambiguous option "c": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, set, share, target, or transfer} {TCL LOOKUP INDEX option c} -note {The prefix c is the start of more than one subcommand.} -tcl 9.1
    error {interp} {wrong # args: should be "interp cmd ?arg ...?"} {TCL WRONGARGS}

    subcommand share {
        synopsis {interp share SRCPATH CHANNEL DESTPATH}
        summary {Gives a channel of one interpreter to a second interpreter too.}
        description {
            Makes CHANNEL of the interpreter SRCPATH a channel of the interpreter DESTPATH as well, with the same name. Both interpreters can use it, and the channel closes when the last of them closes it.
        }
        returns {An empty string.}
        flags {--allow interp,file,channels}
        see {{interp transfer} {interp create} close}
        example {set c [interp create]; set f [open s.txt w]; interp share {} $f $c; expr {$f in [interp eval $c chan names]}} 1
        error {interp share} {wrong # args: should be "interp share srcPath channelId destPath"} {TCL WRONGARGS} -tcl 8.6
        error {interp share} {wrong # args: should be "interp share srcPath channel destPath"} {TCL WRONGARGS} -tcl 9.1
    }
    subcommand transfer {
        synopsis {interp transfer SRCPATH CHANNEL DESTPATH}
        summary {Moves a channel from one interpreter to a second interpreter.}
        description {
            Moves CHANNEL from the interpreter SRCPATH to the interpreter DESTPATH, with the same name. After the move, SRCPATH has no channel with that name.
        }
        returns {An empty string.}
        flags {--allow interp,file,channels}
        see {{interp share} {interp create} close}
        example {set c [interp create]; set f [open t.txt w]; interp transfer {} $f $c; list [expr {$f in [chan names]}] [expr {$f in [interp eval $c chan names]}]} {0 1}
        error {interp transfer} {wrong # args: should be "interp transfer srcPath channelId destPath"} {TCL WRONGARGS} -tcl 8.6
        error {interp transfer} {wrong # args: should be "interp transfer srcPath channel destPath"} {TCL WRONGARGS} -tcl 9.1
    }
    subcommand create {
        synopsis {interp create ?-safe? ?-capabilities LIST? ?-meter NAME? ?--? ?PATH?}
        summary {Makes a new child interpreter and gives its path.}
        description {
            Makes a new interpreter at PATH and gives PATH. With no PATH the name is `interpN`, with the first N from 0 that no child of the current interpreter has. A PATH with more than one name makes a child of the interpreter of the path before the last name, and that interpreter must exist.

            A new child has the commands of a new interpreter and the capabilities of its parent. With `-safe` it is a safe interpreter, with the commands of the safe interpreter of Tcl: the safe ones are visible, such as `chan`, `clock`, and `interp`, and the others are hidden, such as `exec`, `open`, `file`, `socket`, and `tcl:file:exists`, which `interp invokehidden` runs and `interp expose` makes visible. A command comes only with the capability of the parent that gives it: a capability that the parent lacks gives no command, not even a hidden one, so with no capability `interp hidden` gives an empty list for a safe child. With `-strict` each command of a capability of the parent is hidden. No command with the name of the path is made: the parent reaches the child through `interp eval`.

            An option can come before or after PATH, and `--` ends the options, for a PATH that starts with `-`.
        }
        returns {The path of the new interpreter.}
        flags {--allow meter}
        see {{interp eval} {interp delete} {interp issafe} safe::interpCreate}
        argument PATH {
            type {interpreter path}
            optional
            summary {The path of the new interpreter: a list of names from the current interpreter.}
        }
        example {interp create} interp0
        example {interp create box} box
        example {interp create {box inner}} {box inner}
        example {interp children box} inner
        example {interp create -- -dash} -dash
        error {interp create box} {interpreter named "box" already exists, cannot create} NONE
        error {interp create a b} {wrong # args: should be "interp create ?-safe? ?--? ?path?"} {TCL WRONGARGS}
        error {interp create -bogus} {bad option "-bogus": must be -safe or --} {TCL LOOKUP INDEX option}
        error {interp create {nope inner}} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        option -safe {
            type flag
            summary {Makes a safe interpreter.}
            description {The child has the visible commands of the safe interpreter of Tcl, which reach no file, process, or socket, and the hidden commands of Tcl, such as `exec`, `open`, and `file`, each one only when the parent has its capability. A safe child of a safe child is safe. `interp issafe` gives 1 for it. A safe child can get one power from its parent through an alias.}
            example {set s [interp create -safe]; interp issafe $s} 1
            example {interp eval $s {info commands exec}} {}
            example {interp create sandbox -safe} sandbox -note {The option can come after PATH.}
            noerrors {A flag has no value to check.}
        }
        option -strict {
            ztcl 1.0.0-beta.17
            type flag
            summary {Hides each command of a capability in a safe child.}
            description {With `-safe`, the child gets each command of each capability of its parent as a hidden command, also the ones that the safe interpreter of Tcl has visible, such as `chan`, `clock`, `time`, and `interp`, and the commands of ztcl such as `ztcl::file` (the hidden command `ztcl:file`). A capability that the parent lacks gives no command. Each child of the child is strict too. An embedder sets `Interp.safe_strict` for each safe child of an interpreter. The message of a bad option lists only `-safe` and `--`.}
            example {set t [interp create -safe -strict]; interp eval $t {info commands interp}} {}
            noerrors {A flag has no value to check.}
        }
        option -capabilities {
            ztcl 1.0.0-beta.26
            value LIST
            type {list of capability names}
            summary {Gives the child only some capabilities of its parent.}
            description {The child gets only the capabilities of LIST, such as `socket` and `file`, and no command of the others. Each name must be a capability that the parent has, visible or hidden: a child never has more capabilities than its parent. An empty list gives the child none. No capability gives `exit`: a child with no `-safe` has the `exit` of its parent, also with an empty list, and can end the program. With `-safe`, the commands of the capabilities of LIST are hidden as usual. Each child of the child has at most its capabilities. The network policy of the child is that of its parent. The message of a bad option lists only `-safe` and `--`.}
            example {interp create -capabilities {} bare; interp eval bare {info commands interp}} {}
            error {interp create -capabilities {bogus} x} {unknown capability "bogus"} {TCL VALUE CAPABILITY}
            error {interp create -capabilities {exec} x} {the parent has no capability "exec"} {TCL VALUE CAPABILITY}
        }
        option -meter {
            ztcl 1.0.0-beta.1
            value NAME
            type {meter name}
            summary {Counts the child in a named meter.}
            description {The compute units, time, memory, and I/O of the child count in the meter NAME of [ztcl::meter](modules/meter/), which the option makes when it does not exist. It needs the capability `meter`, and with no capability `meter` the option is a bad option. The message of a bad option lists only `-safe` and `--` in each case.}
            example {interp create -meter billing job} job
            example {dict get [ztcl::meter get billing] name} billing
            error {interp create -meter} {bad option "-meter": must be -safe or --} {TCL LOOKUP INDEX option} -note {The option has no value.}
        }
        option -- {
            type flag
            summary {Ends the options.}
            description {The word after `--` is PATH, also when it starts with `-`.}
            example {interp create -safe -- -x} -x
            noerrors {A flag has no value to check.}
        }
    }

    subcommand eval {
        synopsis {interp eval PATH ARG ?ARG ...?}
        summary {Runs a script in a child interpreter and gives its result.}
        description {
            Joins the ARG words with spaces, as `concat` does, and runs the result as a script in the interpreter of PATH, at its global level. The result of the script is the result of the command.

            An error in the script is an error of `interp eval`, with the message and the `-errorcode` of the child. The variables and the procs of the child stay after the call, so the next `interp eval` sees them.
        }
        returns {The result of the script.}
        see {{interp create} {interp alias} eval}
        argument PATH {
            type {interpreter path}
            summary {The interpreter that runs the script.}
        }
        argument ARG {
            type string
            repeats
            summary {A part of the script.}
        }
        example {set c [interp create]; interp eval $c {set x 5}} 5
        example {interp eval $c {incr x}} 6
        example {interp eval $c set y 2} 2 -note {The words join into the script `set y 2`.}
        example {interp eval {} {expr {1 + 1}}} 2 -note {The path {} is the current interpreter.}
        error {interp eval $c {expr 1/0}} {divide by zero} {ARITH DIVZERO {divide by zero}}
        error {interp eval nope {set x 1}} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        error {interp eval $c} {wrong # args: should be "interp eval path arg ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand alias {
        synopsis {interp alias SRCPATH SRCCMD}
        synopsis {interp alias SRCPATH SRCCMD {}}
        synopsis {interp alias SRCPATH SRCCMD TARGETPATH TARGETCMD ?ARG ...?}
        summary {Makes, reads, or removes a command of one interpreter that runs a command of another.}
        description {
            With a target, makes the command SRCCMD in the interpreter of SRCPATH. A call of SRCCMD runs TARGETCMD in the interpreter of TARGETPATH, with the ARG words first and the words of the call after them, and gives its result. TARGETCMD runs at the global level of its interpreter, so a child can run a command of the parent that the child does not have. An alias deletes a command of the same name and takes its place.

            With only SRCPATH and SRCCMD, gives the target words of the alias: TARGETCMD and the ARG words. A name that is no alias gives an empty string. With an empty word in place of the target, removes the alias.

            An error of the target is an error of the call in the child, with the message and the `-errorcode` of the target. The target command is looked up at each call. Two aliases that call each other stop at the nesting limit.
        }
        returns {SRCCMD for a new alias, the target words for a read, or an empty string for a remove.}
        see {{interp aliases} {interp target} {interp eval}}
        argument SRCPATH {
            type {interpreter path}
            summary {The interpreter of the new command.}
        }
        argument SRCCMD {
            type {command name}
            summary {The name of the command in that interpreter.}
        }
        argument TARGETPATH {
            type {interpreter path}
            optional
            summary {The interpreter that runs the target command, often `{}` for the current one.}
        }
        argument TARGETCMD {
            type {command name}
            optional
            summary {The command that runs for a call.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {A word that goes before the words of each call.}
        }
        example {set c [interp create -safe]; interp alias $c up {} string toupper} up
        example {interp eval $c {up hello}} HELLO
        example {interp alias $c up} {string toupper}
        example {interp alias $c up {}; lsearch -exact [interp aliases $c] up} -1
        example {interp alias {} count {} llength; count {a b c}} 3
        error {interp alias $c y nope llength} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        error {interp alias $c a b} {wrong # args: should be "interp alias slavePath slaveCmd ?masterPath masterCmd? ?arg ...?"} {TCL WRONGARGS} -tcl 8.6
        error {interp alias $c a b} {wrong # args: should be "interp alias childPath childCmd ?targetPath targetCmd? ?arg ...?"} {TCL WRONGARGS} -tcl 9.1
        error {interp alias $c nosuch {}} {alias "nosuch" not found} {TCL LOOKUP ALIAS nosuch}
        error {interp alias {} loop {} loop} {cannot define or rename alias "loop": would create a loop} {TCL OPERATION INTERP ALIASLOOP}
        error {interp alias $c bad {} nosuch; interp eval $c bad} {invalid command name "nosuch"} {TCL LOOKUP COMMAND nosuch} -note {The target is looked up at each call.}
    }

    subcommand aliases {
        synopsis {interp aliases ?PATH?}
        summary {Gives the names of the aliases of an interpreter.}
        description {Gives the name of each alias in the interpreter of PATH, or of the current interpreter with no PATH. An alias that a script renamed to `{}` is gone from the list.}
        returns {A list of command names.}
        see {{interp alias} {interp target}}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The interpreter.}
        }
        example {set c [interp create]; interp alias $c a {} list; interp alias $c b {} list; lsort [interp aliases $c]} {a b}
        example {interp eval $c {rename a {}}; interp aliases $c} b
        example {interp aliases} {}
        error {interp aliases nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
    }

    subcommand delete {
        synopsis {interp delete ?PATH ...?}
        summary {Removes child interpreters.}
        description {Removes the interpreter of each PATH, with its children and their children. The commands, the variables, and the aliases of a removed interpreter are gone. With no PATH, no interpreter is removed. The paths go in order, and the first one that does not exist stops the command with an error.}
        returns {An empty string.}
        see {{interp create} {interp exists}}
        argument PATH {
            type {interpreter path}
            optional
            repeats
            summary {An interpreter to remove.}
        }
        example {interp create a; interp create {a b}; interp delete a; interp exists {a b}} 0
        example {interp create x; interp create y; interp delete x y; interp children} {}
        example {interp delete} {}
        error {interp delete nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        error {interp delete {}} {cannot delete the current interpreter} NONE
    }

    subcommand exists {
        synopsis {interp exists ?PATH?}
        summary {Tests if an interpreter exists.}
        description {Gives 1 when PATH names an interpreter, else 0. With no PATH, or with `{}`, the path is the current interpreter, which exists.}
        returns {1 or 0.}
        see {{interp children} {interp create}}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The path to test.}
        }
        example {interp create box; interp exists box} 1
        example {interp exists nope} 0
        example {interp exists} 1
        error {interp exists a b} {wrong # args: should be "interp exists ?path?"} {TCL WRONGARGS}
    }

    subcommand children {
        synopsis {interp children ?PATH?}
        summary {Gives the names of the children of an interpreter.}
        description {Gives the name of each child of the interpreter of PATH, or of the current interpreter with no PATH. The list has only the direct children: a child of a child is in the list of its own parent. The order of the list is not the order of the creation, so sort it for a fixed order.}
        returns {A list of names.}
        see {{interp slaves} {interp exists}}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The interpreter.}
        }
        example {interp create a; interp create b; lsort [interp children]} {a b}
        example {interp create {a c}; interp children a} c
        error {interp children nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        error {interp children a b} {wrong # args: should be "interp children ?path?"} {TCL WRONGARGS}
    }

    subcommand slaves {
        synopsis {interp slaves ?PATH?}
        summary {Gives the names of the children of an interpreter, with the old name of interp children.}
        description {The same command as `interp children`. ztcl has it in each Tcl release, for old scripts. A new script uses `interp children`.}
        returns {A list of names.}
        see {{interp children}}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The interpreter.}
        }
        example {interp create a; interp slaves} a
        error {interp slaves nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
    }

    subcommand cancel {
        synopsis {interp cancel ?-unwind? ?--? ?PATH? ?RESULT?}
        summary {Stops the script that runs in an interpreter with an error.}
        description {
            Stops the script that runs in the interpreter of PATH, or in the current interpreter with no PATH, with the error `eval canceled` and the `-errorcode` `TCL CANCEL ICANCEL {eval canceled}`. With RESULT, the message is RESULT and the last word of the `-errorcode` is RESULT.

            The error comes at the next command that the canceled script starts after the cancel, so a cancel through an alias stops the script at the command after the alias. A `catch` in the canceled script stops the error, and the script goes on after it. With `-unwind`, the error goes through each `catch` of the interpreter and is an error of the call that started the script, with the message `eval unwound` and the `-errorcode` `TCL CANCEL IUNWIND {eval unwound}`.

            A script of the parent calls it through an alias of the child, or from another thread. A cancel of an interpreter that runs no script stops the next script of that interpreter. `interp cancel` with no PATH stops the script that calls it.
        }
        returns {An empty string.}
        see {{interp eval} {thread cancel} catch}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The interpreter to stop.}
        }
        argument RESULT {
            type string
            optional
            summary {The message of the error, in place of `eval canceled`.}
        }
        example {set c [interp create]; interp alias $c stop {} interp cancel $c; interp eval $c {catch {stop; set x 1} m; set m}} {eval canceled}
        example {interp eval $c {set y 2}} 2 -note {The child runs the next script.}
        example {interp alias $c stop2 {} interp cancel $c bye; interp eval $c {catch {stop2; set x 1} m o; list $m [dict get $o -errorcode]}} {bye {TCL CANCEL ICANCEL bye}}
        error {interp cancel nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        error {interp cancel -bogus} {bad option "-bogus": must be -unwind or --} {TCL LOOKUP INDEX option -bogus}
        error {interp cancel a b c} {wrong # args: should be "interp cancel ?-unwind? ?--? ?path? ?result?"} {TCL WRONGARGS}
        option -unwind {
            type flag
            summary {Makes the error go through each catch of the interpreter.}
            description {The error `eval unwound` goes up through each `catch` and `try` of the canceled interpreter, and the call in the parent gets it.}
            example {set d [interp create]; interp alias $d stop {} interp cancel -unwind $d; catch {interp eval $d {catch {stop; set x 1} m; set m}} r; set r} {eval unwound}
            error {set e [interp create]; interp alias $e stop {} interp cancel -unwind $e; interp eval $e {catch {stop; set x 1}}} {eval unwound} {TCL CANCEL IUNWIND {eval unwound}}
        }
        option -- {
            type flag
            summary {Ends the options.}
            description {The word after `--` is PATH, also when it starts with `-`.}
            example {interp create -- -k; interp cancel -- -k} {}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand issafe {
        synopsis {interp issafe ?PATH?}
        summary {Tests if an interpreter is safe.}
        description {Gives 1 when the interpreter of PATH is safe, else 0. With no PATH, the path is the current interpreter. `interp marktrusted` makes a safe interpreter trusted.}
        returns {1 or 0.}
        see {{interp create} {interp marktrusted}}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The interpreter.}
        }
        example {interp create -safe s; interp issafe s} 1
        example {interp create t; interp issafe t} 0
        example {interp issafe} 0
        error {interp issafe nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
    }

    subcommand hide {
        synopsis {interp hide PATH CMD ?NAME?}
        summary {Makes a command of an interpreter hidden from its scripts.}
        description {Removes CMD from the commands that the scripts of the interpreter of PATH can call, and keeps it as the hidden command NAME, or CMD with no NAME. Only `interp invokehidden` from an interpreter above it runs a hidden command, and `interp expose` makes it visible again.}
        returns {An empty string.}
        see {{interp expose} {interp hidden} {interp invokehidden}}
        argument PATH {
            type {interpreter path}
            summary {The interpreter.}
        }
        argument CMD {
            type {command name}
            summary {The command to hide.}
        }
        argument NAME {
            type string
            optional
            summary {The name of the hidden command, CMD by default.}
        }
        example {set c [interp create]; interp hide $c set; interp hidden $c} set
        example {catch {interp eval $c {set a 1}} m; set m} {invalid command name "set"}
        example {interp hide $c list hlist; lsort [interp hidden $c]} {hlist set}
        error {interp hide $c nope} {unknown command "nope"} {TCL LOOKUP COMMAND nope}
        error {interp hide $c set ::s} {cannot use namespace qualifiers in hidden command token (rename)} {TCL VALUE HIDDENTOKEN}
        error {interp hide $c} {wrong # args: should be "interp hide path cmdName ?hiddenCmdName?"} {TCL WRONGARGS}
    }

    subcommand expose {
        synopsis {interp expose PATH NAME ?CMD?}
        summary {Makes a hidden command of an interpreter visible again.}
        description {Makes the hidden command NAME of the interpreter of PATH a command that its scripts can call, with the name CMD, or NAME with no CMD.}
        returns {An empty string.}
        see {{interp hide} {interp hidden}}
        argument PATH {
            type {interpreter path}
            summary {The interpreter.}
        }
        argument NAME {
            type string
            summary {The name of the hidden command.}
        }
        argument CMD {
            type {command name}
            optional
            summary {The new name of the command, NAME by default.}
        }
        example {set c [interp create]; interp hide $c set; interp expose $c set; interp eval $c {set a 1}} 1
        example {interp hide $c set hs; interp expose $c hs put; interp eval $c {put b 2}} 2
        error {interp expose $c nope} {unknown hidden command "nope"} {TCL LOOKUP HIDDENTOKEN nope}
        error {interp expose $c set ::s} {cannot expose to a namespace (use expose to toplevel, then rename)} {TCL EXPOSE NON_GLOBAL}
        error {interp expose $c} {wrong # args: should be "interp expose path hiddenCmdName ?cmdName?"} {TCL WRONGARGS}
    }

    subcommand hidden {
        synopsis {interp hidden ?PATH?}
        summary {Gives the names of the hidden commands of an interpreter.}
        description {Gives the name of each hidden command of the interpreter of PATH, or of the current interpreter with no PATH. A new interpreter has no hidden commands. A new safe interpreter has the hidden commands of the safe interpreter of Tcl whose capabilities its parent has, and none when its parent has no capability. With `-strict` it has each command of the capabilities of its parent, and a command of a namespace has the name of Tcl: `ztcl:file` for `::ztcl::file`.}
        returns {A list of names.}
        see {{interp hide} {interp invokehidden}}
        argument PATH {
            type {interpreter path}
            optional
            default {{}}
            summary {The interpreter.}
        }
        example {set c [interp create]; interp hidden $c} {}
        example {interp hide $c list; interp hidden $c} list
        error {interp hidden nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        difference {Tcl hides the same commands in each safe interpreter. ztcl hides only the ones whose capabilities the parent has, so the list depends on those capabilities, and it is empty when the parent has none. `load` is hidden only when the parent has a `load`.}
    }

    subcommand invokehidden {
        synopsis {interp invokehidden PATH ?-namespace NS? ?-global? ?--? NAME ?ARG ...?}
        summary {Runs a hidden command of an interpreter.}
        description {Runs the hidden command NAME of the interpreter of PATH with the ARG words, and gives its result. The command runs in that interpreter, so a `set` sets a variable of the child. It runs in the current frame of that interpreter. With `-namespace` it runs in the namespace NS, as with `namespace eval`, which makes NS when it does not exist, and with `-global` in the global namespace. Both run in a frame on top of the global frame, so `info level` gives 1. The later of `-global` and `-namespace` wins. `--` ends the options. A hidden command of a capability of a safe child has that capability while it runs, and `interp expose` gives the capability to the child for good: a capability of its parent. In a safe child, `file` refuses the subcommands that Tcl hides, also through `interp invokehidden`: the hidden commands `tcl:file:NAME` run them.}
        returns {The result of the hidden command.}
        see {{interp hide} {interp hidden}}
        argument PATH {
            type {interpreter path}
            summary {The interpreter.}
        }
        argument NAME {
            type string
            summary {The name of the hidden command.}
        }
        argument ARG {
            type string
            optional
            repeats
            summary {An argument of the command.}
        }
        example {set c [interp create]; interp hide $c set; interp invokehidden $c set a 5} 5
        example {interp expose $c set; interp eval $c {set a}} 5
        example {interp hide $c set; interp invokehidden $c -namespace ns set x 1; interp eval $c {info exists ns::x}} 1 -note {With `-namespace`, the variable is a variable of the namespace.}
        error {interp invokehidden $c nope} {invalid hidden command name "nope"} {TCL LOOKUP HIDDENTOKEN nope}
        error {interp invokehidden $c -bogus set b 1} {bad option "-bogus": must be -global, -namespace, or --} {TCL LOOKUP INDEX option -bogus}
        error {interp invokehidden $c} {wrong # args: should be "interp invokehidden path ?-namespace ns? ?-global? ?--? cmd ?arg ..?"} {TCL WRONGARGS}
        option -namespace {
            type {string}
            summary {Runs the hidden command in the namespace NS.}
        }
        option -global {
            type {flag}
            summary {Runs the hidden command in the global namespace.}
        }
    }

    subcommand limit {
        synopsis {interp limit PATH TYPE ?-OPTION VALUE ...?}
        summary {Reads or sets the command limit, the time limit, the memory limit, or the channel limit of a child.}
        description {
            Bounds the work of the child of PATH, so that a parent can stop a child that runs with no end. TYPE is `commands`, `time`, `memory`, or `channels`, or a unique prefix of one (`c` is `commands`, as in Tcl). With no option, gives a dictionary of the options of the limit. With one option, gives its value. With pairs of an option and a value, sets them and gives an empty string. Each value is checked before any change.

            The command limit counts compute units, the count that `info cmdcount` gives in the child, so the limit stops the child at the same point in the interpreter and in the JIT, on each run. `-value N` stops the child when its count reaches N; an empty value removes the limit. The units of the child's own children count in the child. The units of an alias into the parent do not.

            The time limit stops the child at a time: `-seconds` since 1970 and `-milliseconds` in that second. It needs the clock of the embedder (the capability `clock`); with no clock, a time limit cannot be set. The clock is read at each `-granularity` × 100 compute units.

            The memory limit stops the child when its live allocations pass `-value` bytes: the count of the child, not of the process: the pages of the heap that the child and its own children took. A value of the parent, such as a large string, does not count in the child. The limit of the parent still holds for the whole tree, so a child of a limited child stops at the lower limit. A child on the heap of its parent, the default, shares the collector of the parent, which keeps a page of the child while any word of the parent looks like an address in it. So the count is not exact: the step at which a child stops can change with the garbage of the parent. A child with a heap of its own, which the embedder turns on (`ztcl_set_child_heap` in C), has an exact count that depends only on its own scripts. It counts its own records too, such as its command tables, so the same limit gives it about 15% fewer steps than a child on the heap of its parent. An empty value removes the limit. `-granularity` is kept for the form of the other types: the memory is checked at each memory point of the child.

            The channel limit is the most open descriptors of the child and its own children together: a file or a socket has 1, and `chan pipe` has 2. Past it, `open`, `socket`, `chan pipe`, and the other commands that open a channel fail with the error code `ZTCL LIMIT CHANNELS`, and a server socket closes each new connection. The child can catch the error, and a channel that it closes makes room again. A child of the child that has files counts with its own descriptor of each root folder, so `interp create` can fail in the same way. A safe child starts with 64, and another child has no limit. A channel that `interp share` or `interp transfer` gives to the child counts too, but that call never fails. It has the option `-value` only, and an empty value removes the limit.

            At a limit of the other types, the `-command` script runs at the global level of the interpreter that set it, and can raise the limit. When the limit is still passed after it, the child stops with the error `command count limit exceeded`, `time limit exceeded`, or `memory limit exceeded`. For the command and time limits, `catch` in the child does not stop that error, and each later command of the child fails until the parent changes the limit. The memory limit ends the current evaluation of the child, with the error code `TCL LIMIT MEMORY`; the value that failed is freed. The text of a result counts too. A list whose text cannot fit in the limit gives the error at once, and the `-command` script does not run. One command cannot take the child past twice its limit, or past the limit and 1 MiB for a small limit: the command then ends with the same error, and the `-command` script does not run. A child that still holds more than the limit fails at its next evaluation, until the parent raises the limit. The parent can catch the error.

            PATH must not be the current interpreter. The command of a child has the same form: `$c limit commands -value 1000`.
        }
        returns {The options of the limit, the value of one option, or an empty string.}
        see {{interp cancel} {info cmdcount} {interp recursionlimit}}
        argument PATH {
            type {interpreter path}
            summary {A child of the current interpreter.}
        }
        argument TYPE {
            type {commands, time, memory, or channels}
            summary {The limit to read or set.}
        }
        option -command {
            type script
            summary {The script that runs at the limit, in the interpreter that set it.}
            description {The script runs at the global level of the interpreter that set it, with no limit of the child, and can raise the limit. An error of the script is dropped. An empty script removes it.}
            example {
                set c [interp create]; set n 0
                interp limit $c commands -value 200 -command {incr n; interp limit $c commands -value 2000}
                interp eval $c {set k 0; while {$k < 300} {incr k}}
                set n
            } 1 -note {The callback raised the limit once, and the loop ended.}
            noerrors {Any text is a script.}
        }
        option -granularity {
            type {integer, 1 or more}
            summary {For the time limit, the reads of the clock: one at each N × 100 units.}
            description {The default is 1 for the command limit and 10 for the time limit. The command limit keeps the value and stops at the exact count.}
            example {set c [interp create]; interp limit $c time -granularity 5; interp limit $c time -granularity} 5
            error {interp limit [interp create] commands -granularity 0} {granularity must be at least 1} {TCL OPERATION INTERP BADVALUE}
        }
        option -value {
            type {integer, 0 or more, or empty}
            summary {The command limit in compute units, the memory limit in bytes, or the channel limit in descriptors.}
            description {For `commands`, the child stops when the count of `info cmdcount` in it reaches the value. For `memory`, the value is the most bytes of the live allocations of the child. For `channels`, the value is the most open descriptors. An empty value removes the limit.}
            example {set c [interp create]; interp limit $c commands -value 500; catch {interp eval $c {while 1 {}}} m; set m} {command count limit exceeded}
            error {interp limit [interp create] commands -value -1} {command limit value must be at least 0} {TCL OPERATION INTERP BADVALUE}
            error {interp limit [interp create] channels -value -1} {channel limit value must be at least 0} {TCL OPERATION INTERP BADVALUE}
            error {interp limit [interp create] memory -value -1} {memory limit value must be at least 0} {TCL OPERATION INTERP BADVALUE}
        }
        option -seconds {
            type {integer, 0 or more, or empty}
            summary {The time limit, in seconds since 1970.}
            description {Needs the clock of the embedder: with no clock, a time limit gives the error `the embedder gave no clock`. An empty value removes the time limit.}
            example {set c [interp create]; interp limit $c time -seconds} {} -note {No time limit is set.}
            error {interp limit [interp create] time -seconds -1} {seconds must be at least 0} {TCL OPERATION INTERP BADVALUE} -tcl 8.6
            error {interp limit [interp create] time -seconds -1} {seconds must be non-negative} {TCL OPERATION INTERP BADVALUE} -tcl 9.1
        }
        option -milliseconds {
            type {integer, 0 or more}
            summary {The milliseconds in the second of `-seconds`.}
            description {A value of 1000 or more adds whole seconds to `-seconds`. It needs a time limit, or `-seconds` in the same call.}
            example {set c [interp create]; interp limit $c time -milliseconds} {}
            error {interp limit [interp create] time -milliseconds 5} {may only set -milliseconds if -seconds is also being set} {TCL OPERATION INTERP BADUSAGE}
        }
        example {set c [interp create]; interp limit $c commands} {-command {} -granularity 1 -value {}}
        example {interp limit $c commands -value 1000; catch {interp eval $c {while 1 {}}} m; set m} {command count limit exceeded}
        example {interp limit $c commands -value {}; interp eval $c {set a 1}} 1
        example {interp limit $c memory -value 2000000; list [catch {interp eval $c {set s x; while 1 {append s $s}}} m o] $m [dict get $o -errorcode]} {1 {memory limit exceeded} {TCL LIMIT MEMORY}}
        example {interp limit [interp create -safe] channels} {-value 64}
        example {interp limit $c memory} {-command {} -granularity 1 -value 2000000}
        error {interp limit {} commands -value 10} {limits on current interpreter inaccessible} {TCL OPERATION INTERP SELF}
        difference {Tcl has no limit type `memory`. The error of a bad type keeps the text of Tcl, which names only `commands` and `time`.}
        error {interp limit $c foo} {bad limit type "foo": must be commands or time} {TCL LOOKUP INDEX {limit type} foo}
    }

    subcommand marktrusted {
        synopsis {interp marktrusted PATH}
        summary {Makes a safe interpreter trusted.}
        description {Marks the interpreter of PATH as not safe, so `interp issafe` gives 0. It adds no command and no capability: the interpreter has the same commands as before.}
        returns {An empty string.}
        see {{interp issafe} {interp create}}
        argument PATH {
            type {interpreter path}
            summary {The interpreter.}
        }
        example {interp create -safe s; interp marktrusted s; interp issafe s} 0
        example {interp eval s {info commands exec}} {} -note {The interpreter has no new command: `exec` stays hidden, or absent.}
        error {interp marktrusted nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
    }

    subcommand bgerror {
        synopsis {interp bgerror PATH ?PREFIX?}
        summary {Reads or sets the handler of background errors of an interpreter.}
        description {
            With no PREFIX, gives the command prefix that the interpreter of PATH runs for an error of a script of the event loop, such as an `after` script. The default is `::tcl::Bgerror`, which calls the procedure `bgerror` when it exists. With PREFIX, sets the prefix and gives it. The handler gets two more words: the message and the dict of options of the error.

            PREFIX is a list of one word or more. The command of a child gives the same as `CHILD bgerror ?PREFIX?`.
        }
        returns {The command prefix of the handler.}
        see {after {interp create}}
        argument PATH {
            type {interpreter path}
            summary {The interpreter, `{}` for the current one.}
        }
        argument PREFIX {
            type list
            optional
            summary {The new command prefix of the handler.}
        }
        example {set c [interp create]; interp bgerror $c} ::tcl::Bgerror
        example {interp bgerror $c {puts hi}} {puts hi}
        example {interp bgerror $c} {puts hi}
        error {interp bgerror $c {}} {cmdPrefix must be list of length >= 1} {TCL OPERATION INTERP BGERRORFORMAT}
        error {interp bgerror $c 1 2} {wrong # args: should be "interp bgerror path ?cmdPrefix?"} {TCL WRONGARGS}
    }

    subcommand debug {
        synopsis {interp debug PATH ?-frame ?BOOL??}
        summary {Reads or turns on the debug flag of frames of an interpreter.}
        description {
            With no option, gives the dict `-frame BOOL` of the interpreter of PATH. With `-frame`, gives the flag, and with BOOL true, turns it on. The flag only goes on, as in Tcl: `-frame 0` after `-frame 1` keeps 1. A new interpreter has it on when the environment variable `TCL_INTERP_DEBUG_FRAME` exists in its parent.

            In Tcl the flag makes `info frame` keep the place of each command of a script that runs through `eval` and its kin.
        }
        difference {ztcl keeps the flag, and `info frame` does not change with it.}
        returns {The dict `-frame BOOL`, or the flag.}
        see {info}
        argument PATH {
            type {interpreter path}
            summary {The interpreter, `{}` for the current one.}
        }
        argument BOOL {
            type boolean
            optional
            summary {With a true value, turns the flag on.}
        }
        example {set c [interp create]; interp debug $c} {-frame 0}
        example {interp debug $c -frame 1} 1
        example {interp debug $c -frame 0} 1 -note {The flag only goes on.}
        error {interp debug $c -bogus} {bad debug option "-bogus": must be -frame} {TCL LOOKUP INDEX {debug option} -bogus}
        error {interp debug $c -frame 1 x} {wrong # args: should be "interp debug path ?-frame ?bool??"} {TCL WRONGARGS}
        option -frame {
            type {flag}
            summary {Gives or sets the flag that keeps the place of each command of a script in `info frame`.}
        }
    }

    subcommand recursionlimit {
        synopsis {interp recursionlimit PATH ?LIMIT?}
        summary {Reads or sets the nesting limit of an interpreter.}
        description {
            With no LIMIT, gives the nesting limit of the interpreter of PATH: the deepest nesting of calls of procs and of `eval`, `uplevel`, and the other commands that run a script, counted as Tcl counts them. The default is 1000, and a new child gets the limit of its parent. With LIMIT, sets it and gives it.

            LIMIT is 1 or more. A script that goes past the limit stops with the error `too many nested evaluations (infinite loop?)`, and `catch` stops that error. A limit below the level of the `interp recursionlimit` command itself fails that command with `falling back due to new recursion limit`, and the new limit stays. The limits of the native stack and of the nesting of scripts stay under each limit: a deeper script stops with the same error before it can harm the host.
        }
        returns {The nesting limit.}
        see {{interp create} proc}
        argument PATH {
            type {interpreter path}
            summary {The interpreter, `{}` for the current one.}
        }
        argument LIMIT {
            type {integer, 1 or more}
            optional
            summary {The new nesting limit.}
        }
        example {set c [interp create]; interp recursionlimit $c} 1000
        example {interp recursionlimit $c 20} 20
        example {interp eval $c {proc f {n} {f [incr n]}; catch {f 0} m; set m}} {too many nested evaluations (infinite loop?)}
        error {interp recursionlimit $c 0} {recursion limit must be > 0} {TCL OPERATION INTERP BADLIMIT}
        error {interp recursionlimit $c x} {expected integer but got "x"} {TCL VALUE NUMBER} -tcl 9.1
        error {interp recursionlimit $c x} {expected integer but got "x"} {TCL VALUE INTEGER} -tcl 8.6
        error {interp recursionlimit $c 5 6} {wrong # args: should be "interp recursionlimit path ?newlimit?"} {TCL WRONGARGS}
    }

    subcommand set {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {interp set PATH VARNAME ?VALUE?}
        summary {Reads or sets a variable of an interpreter.}
        description {Reads the global variable VARNAME of the interpreter of PATH, or sets it to VALUE, as `set` in that interpreter does. No trace of the current interpreter runs.}
        returns {The value of the variable.}
        see {{interp eval} set}
        argument PATH {
            type {interpreter path}
            summary {The interpreter.}
        }
        argument VARNAME {
            type {variable name}
            summary {The name of the variable.}
        }
        argument VALUE {
            type string
            optional
            summary {The new value.}
        }
        example {interp create iset; interp set iset v 5; interp eval iset {set v}} 5
        error {interp set {} nov} {can't read "nov": no such variable} {TCL LOOKUP VARNAME nov}
        error {interp set nosuch v} {could not find interpreter "nosuch"} {TCL LOOKUP INTERP nosuch}
        error {interp set} {wrong # args: should be "interp set path varName ?value?"} {TCL WRONGARGS}
    }

    subcommand target {
        synopsis {interp target PATH ALIAS}
        summary {Gives the interpreter of the target of an alias.}
        description {Gives the path of the interpreter that runs the target of the alias ALIAS in the interpreter of PATH, from the current interpreter: an empty string for the current one, and `a` for its child `a`. A target that is not the current interpreter or below it is an error. ALIAS is the name that the alias was made with, also after a `rename`.}
        returns {An interpreter path.}
        see {{interp alias} {interp aliases}}
        argument PATH {
            type {interpreter path}
            summary {The interpreter of the alias.}
        }
        argument ALIAS {
            type {command name}
            summary {The name of the alias.}
        }
        example {set c [interp create]; interp alias $c up {} string toupper; interp target $c up} {}
        example {interp create a; interp create b; interp alias a x b set; interp target a x} b
        error {interp alias a y {} set; interp eval a {interp target {} y}} {target interpreter for alias "y" in path "" is not my descendant} {TCL OPERATION INTERP TARGETSHROUDED} -note {The path counts from the interpreter that runs `interp target`, and the target here is its parent.}
        error {interp target $c nope} {alias "nope" in path "interp0" not found} {TCL LOOKUP ALIAS nope}
        error {interp target $c} {wrong # args: should be "interp target path alias"} {TCL WRONGARGS}
    }
}
