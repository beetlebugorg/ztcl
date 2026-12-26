# The command reference: info. The format is in
# docs/dev/reference-format.md.

command info {
    area introspection
    since 1.0.0-beta.1
    synopsis {info SUBCOMMAND ?ARG ...?}
    summary {The commands that give facts about the interpreter: its commands, procs, variables, and the levels of the running code.}
    description {
        The commands that give facts about the interpreter. They list the commands, the procs, and the variables, read the arguments and the body of a proc, and give the levels of the call stack and of the running code. Other subcommands give the version of Tcl that ztcl follows and the stack of the last error.

        The first argument names the subcommand, and a unique prefix of its name is enough: `info cmdc` is `info cmdcount`. A prefix of two or more subcommands, such as `info c`, is an error.

        Tcl 9.1 adds `info cmdtype`, `info constant`, and `info consts`, and the message of an unknown subcommand lists them. In Tcl 9.1, `info cmd` is a prefix of two subcommands, `cmdcount` and `cmdtype`.

        In an interpreter with no capability, `info hostname` gives `localhost`, `info nameofexecutable` gives an empty string, and `info library` is an error, so these subcommands read no fact of the host.
    }
    returns {The result of the subcommand.}
    see {namespace proc uplevel upvar}
    example {proc f {a {b 2}} {}; info args f} {a b}
    example {proc f {} {dict get [info frame 0] proc}; f} ::f
    example {info complete "set x \{"} 0
    example {info patchlevel} 9.1.0 -tcl 9.1
    example {info patchlevel} 8.6.16 -tcl 8.6
    example {string is integer [info cmdc]} 1 -note {A unique prefix of a subcommand is the subcommand.}
    error {info} {wrong # args: should be "info subcommand ?arg ...?"} {TCL WRONGARGS}
    error {info bogus} {unknown or ambiguous subcommand "bogus": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} {TCL LOOKUP INDEX subcommand} -tcl 8.6
    error {info bogus} {unknown or ambiguous subcommand "bogus": must be args, body, class, cmdcount, cmdtype, commands, complete, constant, consts, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} {TCL LOOKUP INDEX subcommand} -tcl 9.1
    error {info c} {unknown or ambiguous subcommand "c": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} {TCL LOOKUP INDEX subcommand} -tcl 8.6
    error {info c} {unknown or ambiguous subcommand "c": must be args, body, class, cmdcount, cmdtype, commands, complete, constant, consts, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars} {TCL LOOKUP INDEX subcommand} -tcl 9.1
    release {Tcl 9.1 adds `info cmdtype`, `info constant`, and `info consts`, and the message of an unknown subcommand lists them.}
    difference {`info frame` has limits that Tcl does not have. The page of [`info frame`](cmd:info frame) lists them.}
    difference {The first word pair of `info errorstack` is INNER and the text of the failed command, where Tcl has the words of its bytecode instruction.}
    difference {In a namespace other than `::`, `info commands` with a pattern with no `::` gives the commands of the current namespace with their full names, such as `::ns::cmd`. Tcl gives the plain names.}

    subcommand commands {
        synopsis {info commands ?PATTERN?}
        summary {Gives the names of the commands that a script can call from the current namespace.}
        description {
            With no PATTERN, gives the name of each command of the current namespace and of the global namespace: the built-in commands, the procs, and each other command. With PATTERN, the list has only the names that match it as a glob pattern.

            A PATTERN with `::`, such as `::ns::*`, lists the commands of that namespace with their full names. In a namespace other than `::`, a PATTERN with no `::` gives each command of the current namespace with its full name, and each global command with its plain name.

            The list is not sorted.
        }
        returns {A list of command names.}
        see {{info procs} {namespace which} rename}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {proc myp {} {}; info commands myp} myp
        example {lsort [info commands lse*]} {lsearch lseq lset} -tcl 9.1
        example {lsort [info commands lse*]} {lsearch lset} -tcl 8.6
        example {namespace eval ns {proc q {} {}}; info commands ::ns::*} ::ns::q
        example {namespace eval ns {proc q {} {}}; namespace eval ns {info commands q}} q
        example {info commands nope} {}
        error {info commands a b} {wrong # args: should be "info commands ?pattern?"} {TCL WRONGARGS}
    }

    subcommand procs {
        synopsis {info procs ?PATTERN?}
        summary {Gives the names of the procs of the current namespace.}
        description {
            Gives the name of each command that `proc` made in the current namespace. A built-in command, such as `lsearch`, is not a proc. With PATTERN, the list has only the names that match it as a glob pattern.

            A PATTERN with `::`, such as `::ns::*`, lists the procs of that namespace with their full names.
        }
        returns {A list of proc names.}
        see {{info commands} {info args} {info body} proc}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {proc myp {} {}; info procs my*} myp
        example {info procs lsearch} {} -note {A built-in command is not a proc.}
        example {
            namespace eval ns {proc a {} {}; proc b {} {}}
            lsort [info procs ::ns::*]
        } {::ns::a ::ns::b}
        example {
            namespace eval ns {proc a {} {}; proc b {} {}}
            namespace eval ns {lsort [info procs]}
        } {a b}
        error {info procs a b} {wrong # args: should be "info procs ?pattern?"} {TCL WRONGARGS}
    }

    subcommand exists {
        synopsis {info exists VAR}
        summary {Tells if a variable has a value.}
        description {
            Gives 1 when the variable VAR has a value, and 0 when it does not. VAR is read as by `set`: a local variable in a proc, a variable of a namespace with `::`, and an element with `NAME(KEY)`. An array has a value, and so has a variable with an empty string.

            A variable that `upvar` or `global` links to a variable with no value gives 0.
        }
        returns {1 or 0.}
        see {set unset {array exists} {namespace exists}}
        argument VAR {
            type {variable name}
            summary {The variable or the element of an array.}
        }
        example {set v 1; info exists v} 1
        example {info exists nope} 0
        example {set e {}; info exists e} 1
        example {array set arr {1 x}; list [info exists arr] [info exists arr(1)] [info exists arr(2)]} {1 1 0}
        example {proc f {} {upvar #0 nothere h; info exists h}; f} 0
        error {info exists} {wrong # args: should be "info exists varName"} {TCL WRONGARGS}
        error {info exists a b} {wrong # args: should be "info exists varName"} {TCL WRONGARGS}
    }

    subcommand vars {
        synopsis {info vars ?PATTERN?}
        summary {Gives the names of the variables that the current scope can read.}
        description {
            In a proc, gives each local variable and each variable that `global`, `upvar`, or `variable` links into the proc. At the global scope, gives the global variables. In `namespace eval`, gives the variables of the namespace and the global variables.

            With PATTERN, the list has only the names that match it as a glob pattern. A PATTERN with `::`, such as `::ns::*`, lists the variables of that namespace with their full names.
        }
        returns {A list of variable names.}
        see {{info locals} {info globals} {info exists}}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {
            proc f {} {global gv; set gv 1; set loc 2; lsort [info vars]}
            f
        } {gv loc}
        example {set v 1; info vars v} v
        example {namespace eval ns {variable q 1}; info vars ::ns::*} ::ns::q
        error {info vars a b} {wrong # args: should be "info vars ?pattern?"} {TCL WRONGARGS}
    }

    subcommand cmdtype {
        tcl 9.1
        since 1.0.0-beta.6
        synopsis {info cmdtype COMMAND}
        summary {Gives the kind of the implementation of a command.}
        description {
            Gives one word for the kind of COMMAND: `proc` for a proc of `proc`, `alias` for an alias of `interp alias`, `import` for a command that `namespace import` made, `ensemble` for an ensemble of `namespace ensemble`, `interp` for the command of a child interpreter, `coroutine` for a coroutine, `object` for an object of TclOO, `privateObject` for the command `my` of an object, and `native` for each other command.

            COMMAND is looked up as a command name is: in the current namespace, then in the global namespace.
        }
        returns {One of `native`, `proc`, `alias`, `import`, `ensemble`, `interp`, `coroutine`, `object`, or `privateObject`.}
        see {{info commands} {info procs} {namespace ensemble} {interp alias}}
        argument COMMAND {
            type {command name}
            summary {The command.}
        }
        example {info cmdtype set} native
        example {proc p {} {}; info cmdtype p} proc
        example {namespace eval a {namespace export f; proc f {} {}}; namespace import a::f; info cmdtype f} import
        example {namespace eval e {namespace export *; proc x {} {}; namespace ensemble create}; info cmdtype e} ensemble
        example {oo::object create obj; info cmdtype obj} object
        error {info cmdtype} {wrong # args: should be "info cmdtype commandName"} {TCL WRONGARGS}
        error {info cmdtype nope} {unknown command "nope"} {TCL LOOKUP COMMAND}
    }

    subcommand constant {
        tcl 9.1
        synopsis {info constant VAR}
        summary {Tells if a variable is a constant of `const`.}
        description {Gives 1 when VAR is a variable that `const` made, and 0 for each other variable and for a name with no variable.}
        returns {1 or 0.}
        see {const {info consts} {info exists}}
        argument VAR {
            type {variable name}
            summary {The variable.}
        }
        example {const k 1; info constant k} 1
        example {set v 1; info constant v} 0
        example {info constant nope} 0
        error {info constant} {wrong # args: should be "info constant varName"} {TCL WRONGARGS}
        error {info constant a b} {wrong # args: should be "info constant varName"} {TCL WRONGARGS}
    }

    subcommand consts {
        tcl 9.1
        synopsis {info consts ?PATTERN?}
        summary {Gives the names of the visible variables that `const` made.}
        description {Gives the name of each variable of the current scope that is a constant of `const`. With PATTERN, the list has only the names that match it as a glob pattern.}
        returns {A list of variable names.}
        see {const {info constant} {info vars}}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {const k 1; set v 2; info consts} k
        example {const k 1; info consts z*} {}
        error {info consts a b} {wrong # args: should be "info consts ?pattern?"} {TCL WRONGARGS}
    }

    subcommand globals {
        synopsis {info globals ?PATTERN?}
        summary {Gives the names of the global variables.}
        description {
            Gives the name of each variable of the global namespace, from any scope. With PATTERN, the list has only the names that match it as a glob pattern. A PATTERN that starts with `::`, such as `::x`, is the same as the PATTERN with no `::`.

            The list has the variables that ztcl makes, such as `tcl_platform`.
        }
        returns {A list of variable names, with no `::`.}
        see {{info vars} {info locals} global}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {set gv 1; proc f {} {info globals gv}; f} gv
        example {set gv 1; info globals ::gv} gv
        error {info globals a b} {wrong # args: should be "info globals ?pattern?"} {TCL WRONGARGS}
    }

    subcommand locals {
        synopsis {info locals ?PATTERN?}
        summary {Gives the names of the local variables of the running proc.}
        description {Gives the name of each local variable of the running proc, with its arguments. A variable that `global`, `upvar`, or `variable` links into the proc is not in the list. At the global scope the list is empty. With PATTERN, the list has only the names that match it as a glob pattern.}
        returns {A list of variable names.}
        see {{info vars} {info args} {info globals}}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {proc f {x} {set y 1; info locals}; f 1} {x y}
        example {proc f {} {global gv; set loc 1; info locals}; f} loc
        example {info locals} {}
        error {info locals a b} {wrong # args: should be "info locals ?pattern?"} {TCL WRONGARGS}
    }

    subcommand args {
        synopsis {info args PROC}
        summary {Gives the names of the arguments of a proc.}
        description {Gives the name of each argument of the proc PROC, in order, with `args` last when the proc has it. A default value is not in the list: `info default` reads it. PROC is a command name, looked up from the current namespace. A built-in command is not a proc and is an error.}
        returns {A list of argument names.}
        see {{info body} {info default} proc}
        argument PROC {
            type {proc name}
            summary {The proc.}
        }
        example {proc f {a {b 2} args} {}; info args f} {a b args}
        example {proc f {} {}; info args f} {}
        example {namespace eval ns {proc q {a} {}}; info args ns::q} a
        error {info args nope} {"nope" isn't a procedure} {TCL LOOKUP PROCEDURE nope}
        error {info args set} {"set" isn't a procedure} {TCL LOOKUP PROCEDURE set}
        error {info args} {wrong # args: should be "info args procname"} NONE
    }

    subcommand body {
        synopsis {info body PROC}
        summary {Gives the body of a proc.}
        description {Gives the body of the proc PROC as `proc` got it. PROC is a command name, looked up from the current namespace. A built-in command is not a proc and is an error.}
        returns {The body of the proc.}
        see {{info args} proc}
        argument PROC {
            type {proc name}
            summary {The proc.}
        }
        example {proc f {a} {return $a}; info body f} {return $a}
        error {info body nope} {"nope" isn't a procedure} {TCL LOOKUP PROCEDURE nope}
        error {info body} {wrong # args: should be "info body procname"} NONE
    }

    subcommand default {
        synopsis {info default PROC ARG VAR}
        summary {Tells if an argument of a proc has a default value, and gives it.}
        description {Gives 1 when the argument ARG of the proc PROC has a default value, and sets the variable VAR to that value. Gives 0 when ARG has no default, and then sets VAR to an empty string. An ARG that is not an argument of PROC is an error.}
        returns {1 or 0.}
        see {{info args} proc}
        argument PROC {
            type {proc name}
            summary {The proc.}
        }
        argument ARG {
            type {argument name}
            summary {The argument of the proc.}
        }
        argument VAR {
            type {variable name}
            summary {The variable that gets the default value.}
        }
        example {proc f {a {b 2}} {}; list [info default f b v] $v} {1 2}
        example {proc f {a {b 2}} {}; list [info default f a v] $v} {0 {}}
        error {proc f {a} {}; info default f zz v} {procedure "f" doesn't have an argument "zz"} NONE
        error {info default set a v} {"set" isn't a procedure} {TCL LOOKUP PROCEDURE set}
        error {info default f} {wrong # args: should be "info default procname arg varname"} {TCL WRONGARGS}
    }

    subcommand level {
        synopsis {info level ?LEVEL?}
        summary {Gives the depth of the call stack, or the words of the call at a level.}
        description {
            With no LEVEL, gives the level of the running proc: 0 at the global scope, 1 in a proc that the global scope calls, and one more for each call below. A script of `uplevel` runs at the level that it names, and `namespace eval` adds no level.

            With LEVEL, gives the words of the call of the proc at that level, as a list. A LEVEL above 0 counts from the global scope: 1 is the outermost call. A LEVEL of 0 or less counts back from the running proc: 0 is the running proc, and -1 is its caller. The global scope has no call, so a LEVEL that names it is an error.
        }
        returns {The level as an integer, or a list of the words of a call.}
        see {uplevel upvar {info frame}}
        argument LEVEL {
            type integer
            optional
            summary {The level of the call: from the global scope above 0, from the running proc at 0 or less.}
        }
        example {info level} 0
        example {proc f {a} {info level 0}; f 5} {f 5}
        example {proc f {} {info level}; proc g {} {f}; g} 2
        example {proc f {} {info level -1}; proc g {x} {f}; g 7} {g 7}
        example {proc f {} {info level 1}; proc g {x} {f}; g 7} {g 7}
        error {info level 1} {bad level "1"} {TCL LOOKUP STACK_LEVEL 1}
        error {info level 0} {bad level "0"} {TCL LOOKUP STACK_LEVEL 0}
        error {info level a} {expected integer but got "a"} {TCL VALUE NUMBER} -tcl 9.1
        error {info level a} {expected integer but got "a"} {TCL VALUE INTEGER} -tcl 8.6
        error {info level 1 2} {wrong # args: should be "info level ?number?"} {TCL WRONGARGS}
    }

    subcommand frame {
        since 1.0.0-beta.5
        synopsis {info frame ?LEVEL?}
        summary {Gives the count of the levels of the running code, or a dict that describes one level.}
        description {
            A level of the running code is the run of a file, of a proc body, or of a script that a command runs, such as the script of `eval` or `uplevel`. These levels are not the levels of `info level`. As in Tcl, a script that `if`, `while`, `for`, `switch`, or `try` runs is a part of the level of its command.

            With no LEVEL, gives the count of the levels. With LEVEL, gives a dict that describes that level. A LEVEL above 0 counts from the outermost level: 1 is the first. A LEVEL of 0 or less counts back from the running level: 0 is the level of the call of `info frame`, and -1 is the level of the command that started it. A LEVEL past either end is an error.

            The dict has these keys:

            - `type`: `source` for code of a file, `proc` for the body of a proc that is not a literal word of a file, and `eval` for a script that a command runs from a value, such as `eval $s`. With no level, as in a command that the host calls, `info frame 0` and `info frame 1` give only the type `precompiled`.
            - `line`: the line of the command, from 1: in its file for the type `source`, and in its script for the types `proc` and `eval`.
            - `file`: the path of the file, for the type `source`.
            - `cmd`: the text of the command that runs at that level. At level 0 it is the call of `info frame`.
            - `proc`: the full name of the proc, when the level is in the body of a proc.
            - `lambda`: the lambda of `apply`, when the level is in the body of a lambda.
            - `method`, with `class` or `object`: the method and its class or object, when the level is in the body of a method of TclOO.
            - `level`: how many levels of `info level` the level is above the running proc: 0 for the running proc and 1 for its caller. A level that is not in the chain of calls of the running proc, such as the level of a call of `uplevel`, has no `level`.

            The body of a proc has the type `source` and the lines of its file when the body is a literal word of the file. Each other proc body has the type `proc`, with lines from 1 in the body.
        }
        returns {The count of the levels, or a dict of one level.}
        see {{info level} {info script} uplevel eval apply}
        argument LEVEL {
            type integer
            optional
            summary {The level: from the outermost level above 0, from the running level at 0 or less.}
        }
        example {proc f {} {dict get [info frame 0] proc}; f} ::f
        example {proc f {} {dict get [info frame 0] type}; f} proc
        example {proc f {} {dict get [info frame 0] cmd}; f} {info frame 0}
        example {proc f {} {dict get [info frame -1] cmd}; proc g {} {f}; g} f
        example {proc f {} {dict get [info frame -1] level}; proc g {} {f}; g} 1
        example {proc f {x} {dict get [info frame 0] line}; f 1} 1
        example {set s {dict get [info frame 0] type}; eval $s} eval
        example {apply {{} {dict get [info frame 0] lambda}}} {{} {dict get [info frame 0] lambda}}
        example {
            oo::class create C {method m {} {info frame 0}}
            dict get [[C new] m] method
        } m
        error {info frame 99} {bad level "99"} {TCL LOOKUP LEVEL 99}
        error {info frame -99} {bad level "-99"} {TCL LOOKUP LEVEL -99}
        error {info frame a} {expected integer but got "a"} {TCL VALUE NUMBER} -tcl 9.1
        error {info frame a} {expected integer but got "a"} {TCL VALUE INTEGER} -tcl 8.6
        error {info frame 1 2} {wrong # args: should be "info frame ?number?"} {TCL WRONGARGS}
        difference {A backslash-newline in a braced word makes the lines after it in that word one line lower than in Tcl. This is true of a proc body and of a script of `if` or another command.}
        difference {A script that runs a second time is bytecode, and then the commands of it that ztcl compiles into its code add no level, also where Tcl adds one, such as `foreach` outside a proc.}
        difference {The body of a method of TclOO has the type `proc` with lines from 1 in the body, where Tcl gives the type `source` with the lines of the file.}
        difference {`interp debug` and its option `-frame` are not in ztcl.}
        difference {In a safe interpreter no level has the type `source`, a `file`, or a line of a file. The type is `proc` or `eval`, and the lines count from 1 in the body or the script. The text of a safe child often stands in a file of its parent, and Tcl gives the child the path of that file.}
    }

    subcommand complete {
        synopsis {info complete SCRIPT}
        summary {Tells if a script has no open brace, bracket, or quote.}
        description {
            Gives 1 when each brace, bracket, and double quote of SCRIPT that opens a word or a substitution has its end, and 0 when one is open. A backslash and a newline at the end continue the command, so they give 0. An empty SCRIPT is complete. A close brace or a close bracket with no open one is complete, and so is a comment.

            A shell uses it to tell when the lines that it read are a full command.
        }
        returns {1 or 0.}
        see {eval {info script}}
        argument SCRIPT {
            type script
            summary {The text to test.}
        }
        example {info complete {set x 1}} 1
        example {info complete "set x \{"} 0
        example {info complete {set x [list a}} 0
        example {info complete "list \"a"} 0
        example {info complete "a \\\n"} 0
        example {info complete "# \{"} 1
        example {info complete {}} 1
        error {info complete} {wrong # args: should be "info complete command"} {TCL WRONGARGS}
        error {info complete a b} {wrong # args: should be "info complete command"} {TCL WRONGARGS}
    }

    subcommand script {
        synopsis {info script ?NAME?}
        summary {Gives the name of the file of the script that runs, or sets it.}
        description {Gives the path of the file that `source` or the `ztcl` program runs, as that command got it. With NAME, sets that name for the rest of the run of the file, and gives NAME.}
        returns {A file path, or an empty string.}
        see {source {info frame}}
        argument NAME {
            type {file path}
            optional
            summary {The new name of the script.}
        }
        example {info script foo.tcl} foo.tcl
        example {info script foo.tcl; info script} foo.tcl
        error {info script a b} {wrong # args: should be "info script ?filename?"} {TCL WRONGARGS}
    }

    subcommand functions {
        synopsis {info functions ?PATTERN?}
        summary {Gives the names of the math functions of `expr`.}
        description {Gives the name of each math function, sorted: each command of the namespace `tcl::mathfunc`, with the ones that a script adds there. With PATTERN, the list has only the names that match it as a glob pattern.}
        returns {A sorted list of function names.}
        see {expr}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {info functions s*} {signbit sin sinh sqrt srand} -tcl 9.1
        example {info functions s*} {sin sinh sqrt srand} -tcl 8.6
        example {proc tcl::mathfunc::twice {v} {expr {$v * 2}}; info functions tw*} twice
        error {info functions a b} {wrong # args: should be "info functions ?pattern?"} {TCL WRONGARGS}
        release {Tcl 9.1 adds the functions `acosh`, `asinh`, `atanh`, `cbrt`, `copysign`, `dim`, `erf`, `erfc`, `exp2`, `expm1`, `fma`, `gamma`, `isfinite`, `isinf`, `isnan`, `isnormal`, `issubnormal`, `isunordered`, `ldexp`, `lgamma`, `log1p`, `log2`, `logb`, `nextafter`, `remainder`, `signbit`, and `trunc`.}
    }

    subcommand cmdcount {
        synopsis {info cmdcount}
        summary {Gives the count of compute units that the interpreter used.}
        description {Gives the count of [compute units](limits/#the-compute-limit) that the interpreter used since it started, also under a compute limit. The count goes up as a script runs, so the difference of two calls is the work between them.}
        returns {An integer.}
        see {ztcl::meter}
        example {string is integer [info cmdcount]} 1
        example {set a [info cmdcount]; set x 1; expr {[info cmdcount] > $a}} 1
        error {info cmdcount x} {wrong # args: should be "info cmdcount"} {TCL WRONGARGS}
        difference {The count is of compute units. Tcl counts the commands that ran, so the numbers differ.}
    }

    subcommand patchlevel {
        synopsis {info patchlevel}
        summary {Gives the full version of Tcl that ztcl follows.}
        description {Gives the value of the global variable `tcl_patchLevel`: `9.1.0`, or `8.6.16` with the flag `--tcl 8.6`. A script that sets that variable changes the result.}
        returns {A version, such as `9.1.0`.}
        see {{info tclversion} package}
        example {info patchlevel} 9.1.0 -tcl 9.1
        example {info patchlevel} 8.6.16 -tcl 8.6
        error {info patchlevel x} {wrong # args: should be "info patchlevel"} {TCL WRONGARGS}
    }

    subcommand tclversion {
        synopsis {info tclversion}
        summary {Gives the major and minor version of Tcl that ztcl follows.}
        description {Gives the value of the global variable `tcl_version`: `9.1`, or `8.6` with the flag `--tcl 8.6`. A script that unsets that variable makes the call an error.}
        returns {A version, such as `9.1`.}
        see {{info patchlevel}}
        example {info tclversion} 9.1 -tcl 9.1
        example {info tclversion} 8.6 -tcl 8.6
        error {info tclversion x} {wrong # args: should be "info tclversion"} {TCL WRONGARGS}
        error {unset ::tcl_version; info tclversion} {can't read "tcl_version": no such variable} NONE
    }

    subcommand library {
        synopsis {info library}
        summary {Gives the value of `tcl_library`, the folder of the Tcl library.}
        description {Gives the value of the global variable `tcl_library`. ztcl has no library of Tcl scripts on disk and sets no `tcl_library`, so the call is an error unless a script sets that variable.}
        returns {The value of `tcl_library`.}
        see {{info script} package}
        example {set ::tcl_library /lib/tcl; set r [info library]; unset ::tcl_library; set r} /lib/tcl
        error {info library} {no library has been specified for Tcl} NONE
        error {info library x} {wrong # args: should be "info library"} {TCL WRONGARGS}
    }

    subcommand loaded {
        synopsis {info loaded ?INTERP?}
        summary {Gives an empty list: ztcl loads no binary package.}
        description {Gives an empty list. INTERP names the current interpreter, with an empty string, or one of its children, and the name of no interpreter is an error.}
        returns {An empty list.}
        see {package}
        argument INTERP {
            type {interpreter path}
            optional
            default {the current interpreter}
            summary {The path of the interpreter: an empty string or a child.}
        }
        example {info loaded} {}
        example {info loaded {}} {}
        error {info loaded nointerp} {could not find interpreter "nointerp"} {TCL LOOKUP INTERP nointerp}
        error {info loaded {} pk} {wrong # args: should be "info loaded ?interp?"} {TCL WRONGARGS} -tcl 8.6
        example {info loaded {} pk} {} -note {In Tcl 9.1 the second word is the name of a package.} -tcl 9.1
        difference {`info loaded` gives an empty list.}
    }

    subcommand nameofexecutable {
        synopsis {info nameofexecutable}
        summary {Gives an empty string in place of the path of the program.}
        description {Gives an empty string, so a script reads no path of the host.}
        returns {An empty string.}
        see {{info script}}
        example {info nameofexecutable} {}
        error {info nameofexecutable x} {wrong # args: should be "info nameofexecutable"} {TCL WRONGARGS}
        difference {Tcl gives the full path of the program.}
    }

    subcommand sharedlibextension {
        synopsis {info sharedlibextension}
        summary {Gives the file extension of a shared library.}
        description {Gives `.so` on each host, also on Windows and macOS.}
        returns {`.so`.}
        see {package}
        example {info sharedlibextension} .so
        error {info sharedlibextension x} {wrong # args: should be "info sharedlibextension"} {TCL WRONGARGS}
        difference {Tcl gives the extension of the host, such as `.dll` on Windows.}
    }

    subcommand hostname {
        synopsis {info hostname}
        summary {Gives the name of the host, or `localhost`.}
        description {An interpreter with the capability `socket` or `env` gets the node name of the machine on Linux, macOS, and FreeBSD. Each other interpreter, and each interpreter on Windows, gets `localhost`, so a script with no capability reads no fact of the host.}
        returns {A host name.}
        see {socket}
        example {info hostname} localhost
        error {info hostname x} {wrong # args: should be "info hostname"} {TCL WRONGARGS}
    }

    subcommand errorstack {
        synopsis {info errorstack ?INTERP?}
        summary {Gives the `-errorstack` of the last error.}
        description {
            Gives the stack of the last error, as the option `-errorstack` of `catch` has it: a list of pairs. The first pair is INNER and the text of the failed command. Then each proc that the error left adds CALL and the words of its call, from the innermost. A `catch` that runs in the script of `uplevel` adds UP and the count of the levels of the `uplevel`.

            INTERP names the current interpreter, with an empty string, or one of its children, and the name of no interpreter is an error.
        }
        returns {A list of pairs.}
        see {catch {info frame} return}
        argument INTERP {
            type {interpreter path}
            optional
            default {the current interpreter}
            summary {The path of the interpreter: an empty string or a child.}
        }
        example {
            proc e1 {} {error boom}
            proc e2 {x} {e1}
            catch {e2 7}
            info errorstack
        } {INNER {error boom} CALL e1 CALL {e2 7}}
        example {catch {set nope}; info errorstack} {INNER {set nope}}
        error {info errorstack nope} {could not find interpreter "nope"} {TCL LOOKUP INTERP nope}
        error {info errorstack a b} {wrong # args: should be "info errorstack ?interp?"} {TCL WRONGARGS}
        difference {The first word pair is INNER and the text of the failed command, where Tcl has the words of its bytecode instruction.}
        difference {An error that leaves the script of `uplevel` adds no UP pair. Tcl adds UP for it.}
    }

    subcommand coroutine {
        synopsis {info coroutine}
        summary {Gives the full name of the running coroutine.}
        description {Gives the full name of the command of the coroutine whose code runs, or an empty string outside each coroutine.}
        returns {A command name, or an empty string.}
        see {coroutine yield}
        example {info coroutine} {}
        example {coroutine co apply {{} {yield [info coroutine]}}} ::co
        error {info coroutine x} {wrong # args: should be "info coroutine"} {TCL WRONGARGS}
    }

    subcommand class {
        synopsis {info class SUBCOMMAND CLASS ?ARG ...?}
        summary {Gives facts about a TclOO class.}
        description {
            Gives a fact about the class CLASS. The subcommands are `call`, `constructor`, `definition`, `destructor`, `filters`, `forward`, `instances`, `methods`, `methodtype`, `mixins`, `subclasses`, `superclasses`, and `variables`, as `info class` of Tcl 8.6. Tcl 9.1 adds `definitionnamespace CLASS ?KIND?`, which gives the definition namespace of `oo::define CLASS definitionnamespace` (TIP 524), or an empty string, and `properties CLASS ?-all? ?-readable|-writable?`, which gives the sorted names of the readable properties of the class, or of its writable ones (TIP 558, `oo::configurable`). `-all` adds the properties of the superclasses and the mixins. Tcl 9.1 also adds `methods CLASS -scope SCOPE`, the methods of the class itself that are `public`, `unexported`, or `private` (TIP 500), and `variables CLASS -private`, the private variables of the class. For example, `methods` gives the public methods that the class defines, `-private` adds the private ones, and `-all` adds the methods that the class gets from its superclasses.

            A CLASS that is an object but not a class is an error, and so is a name with no object.
        }
        returns {The fact, by the subcommand.}
        see {{info object} oo::class oo::define}
        argument CLASS {
            type {class name}
            summary {The class.}
        }
        example {
            oo::class create Pt {variable x; method move {d} {incr x $d}; method Hid {} {}}
            list [info class methods Pt] [lsort [info class methods Pt -private]]
        } {move {Hid move}}
        example {oo::class create Pb; info class superclasses Pb} ::oo::object
        example {
            oo::class create Pc {method move {d} {incr x $d}}
            info class definition Pc move
        } {d {incr x $d}}
        error {info class} {wrong # args: should be "info class subcommand ?arg ...?"} {TCL WRONGARGS}
        example {info class definitionnamespace oo::class} ::oo::define -tcl 9.1
        error {info class bogus C} {unknown or ambiguous subcommand "bogus": must be call, constructor, definition, destructor, filters, forward, instances, methods, methodtype, mixins, subclasses, superclasses, or variables} {TCL LOOKUP SUBCOMMAND bogus} -tcl 8.6
        error {info class bogus C} {unknown or ambiguous subcommand "bogus": must be call, constructor, definition, definitionnamespace, destructor, filters, forward, instances, methods, methodtype, mixins, properties, subclasses, superclasses, or variables} {TCL LOOKUP SUBCOMMAND bogus} -tcl 9.1
        error {info class methods nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
        error {oo::object create p1; info class methods p1} {"p1" is not a class} {TCL LOOKUP CLASS p1}
        example {
            oo::configurable create Pp {property b a}
            info class properties Pp
        } {-a -b} -tcl 9.1
        error {info class properties Pp -foo} {bad option "-foo": must be -all, -readable, or -writable} {TCL LOOKUP INDEX option -foo} -tcl 9.1
    }

    subcommand object {
        synopsis {info object SUBCOMMAND OBJECT ?ARG ...?}
        summary {Gives facts about a TclOO object.}
        description {
            Gives a fact about the object OBJECT. The subcommands are `call`, `class`, `definition`, `filters`, `forward`, `isa`, `methods`, `methodtype`, `mixins`, `namespace`, `variables`, and `vars`, as `info object` of Tcl 8.6. Tcl 9.1 adds `creationid OBJECT`, a number that no other object of the interpreter has, and `properties OBJECT ?-all? ?-readable|-writable?`, as `info class properties`. `methods OBJECT -scope SCOPE` and `variables OBJECT -private` work as for a class. For example, `class` gives the class of the object, `vars` gives the variables of its namespace, and `isa` tests a fact such as `isa object` or `isa typeof`.

            `info object isa object NAME` and `info object isa typeof NAME CLASS` give 0 for a NAME with no object, and `class`, `methods`, and `vars` give an error for it. `isa typeof` reads the class of the object. `isa mixin` reads the mixins of the object itself.
        }
        returns {The fact, by the subcommand.}
        see {{info class} oo::class oo::define}
        argument OBJECT {
            type {object name}
            summary {The object.}
        }
        difference {In Tcl 9.1, `info object mixins` of a class also gives an internal class with the methods of `classmethod`, such as `::oo::Obj12:: oo ::delegate`. ztcl gives the mixins of the script only.}
        example {
            oo::class create Pt {variable x; constructor {} {set x 0}}
            Pt create p1
            list [info object class p1] [info object vars p1] [info object isa typeof p1 Pt]
        } {::Pt x 1}
        example {info object isa object nope} 0
        error {info object} {wrong # args: should be "info object subcommand ?arg ...?"} {TCL WRONGARGS}
        error {info object bogus o} {unknown or ambiguous subcommand "bogus": must be call, class, definition, filters, forward, isa, methods, methodtype, mixins, namespace, variables, or vars} {TCL LOOKUP SUBCOMMAND bogus} -tcl 8.6
        error {info object bogus o} {unknown or ambiguous subcommand "bogus": must be call, class, creationid, definition, filters, forward, isa, methods, methodtype, mixins, namespace, properties, variables, or vars} {TCL LOOKUP SUBCOMMAND bogus} -tcl 9.1
        example {string is entier [info object creationid p1]} 1 -tcl 9.1
        error {info object class nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
    }
}
