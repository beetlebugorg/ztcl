# The command reference: namespace. The format is in
# docs/dev/reference-format.md.

command namespace {
    area procs
    since 1.0.0-beta.1
    synopsis {namespace SUBCOMMAND ?ARG ...?}
    summary {The commands for namespaces: named groups of commands and variables.}
    description {
        A namespace is a named group of commands, variables, and other namespaces. `::` is the global namespace, and `a::b` is the namespace `b` in `a`. A name that starts with `::` is a full name from the global namespace. Another name, such as `a::b`, is read from the current namespace.

        A command name with no `::` is looked up in the current namespace, then in each namespace of its `namespace path`, and then in the global namespace. A variable name with no `::` in a namespace script is a variable of that namespace.

        The first argument names the subcommand, and a unique prefix of its name is enough: `namespace cur` is `namespace current`.
    }
    returns {The result of the subcommand.}
    see {proc variable apply {info commands} {info vars}}
    example {
        namespace eval jot {proc add {} {return added}; namespace export add; namespace ensemble create}
        jot add
    } added
    example {namespace tail ::a::b::c} c
    example {namespace qualifiers ::a::b::c} ::a::b
    example {namespace eval ::cnt {variable n 0; proc bump {} {variable n; incr n}}; cnt::bump} 1
    example {namespace cur} :: -note {A unique prefix of a subcommand is the subcommand.}
    error {namespace} {wrong # args: should be "namespace subcommand ?arg ...?"} {TCL WRONGARGS}
    error {namespace bogus} {unknown or ambiguous subcommand "bogus": must be children, code, current, delete, ensemble, eval, exists, export, forget, import, inscope, origin, parent, path, qualifiers, tail, unknown, upvar, or which} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand eval {
        synopsis {namespace eval NS ARG ?ARG ...?}
        summary {Runs a script in a namespace, and makes the namespace when it does not exist.}
        description {
            Joins the ARG words as `concat` does and runs the result in the namespace NS. A NS that does not exist is made, with each namespace of its path. A relative NS is read from the current namespace, so `namespace eval b` in `a` is `::a::b`.

            In the script, `namespace current` is NS, a new proc goes in NS, and `variable` makes a variable of NS. A plain `set` of a name with no `::` also sets a variable of NS. An error in the script is the error of `namespace eval`.
        }
        returns {The result of the script.}
        see {{namespace inscope} {namespace current} variable}
        argument NS {
            type {namespace name}
            summary {The namespace, made when it does not exist.}
        }
        argument ARG {
            type script
            repeats
            summary {A part of the script, joined as by `concat`.}
        }
        example {namespace eval a::b::c {namespace current}} ::a::b::c
        example {namespace eval a {namespace eval b {namespace current}}} ::a::b
        example {
            namespace eval q {variable x 5}
            set q::x
        } 5
        example {
            namespace eval q2 {set y 6}
            list [info exists q2::y] [info exists ::y]
        } {1 0} -note {set of a plain name makes a variable of the namespace.}
        example {namespace eval a set w 2} 2
        error {namespace eval a} {wrong # args: should be "namespace eval name arg ?arg...?"} {TCL WRONGARGS}
        error {namespace eval a {error boom}} boom NONE
    }

    subcommand current {
        synopsis {namespace current}
        summary {Gives the full name of the current namespace.}
        description {Gives the full name of the namespace where the code runs: `::` at the global scope, the namespace of `namespace eval`, or the namespace of a proc while its body runs.}
        returns {A full namespace name, such as `::` or `::a::b`.}
        see {{namespace eval} {namespace parent}}
        example {namespace current} ::
        example {namespace eval a {namespace current}} ::a
        example {
            namespace eval a {proc where {} {namespace current}}
            a::where
        } ::a
        error {namespace current x} {wrong # args: should be "namespace current"} {TCL WRONGARGS}
    }

    subcommand children {
        synopsis {namespace children ?NS? ?PATTERN?}
        summary {Gives the namespaces in a namespace.}
        description {
            Gives the full name of each namespace in NS, the current namespace by default. Only the namespaces one level down are in the list. With PATTERN, the list has only the names that match it as a glob pattern. A PATTERN with no `::` at the start matches against the names in NS: `a*` in `::` is `::a*`.

            A NS that does not exist gives an empty list.
        }
        returns {A list of full namespace names.}
        see {{namespace parent} {namespace exists}}
        argument NS {
            type {namespace name}
            default {the current namespace}
            optional
            summary {The namespace to list.}
        }
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The names to keep.}
        }
        example {
            namespace eval a::b {}
            namespace children ::a
        } ::a::b
        example {namespace children :: a*} ::a
        example {namespace children ::a::b} {}
        error {namespace children nope} {namespace "nope" not found in "::"} {TCL LOOKUP NAMESPACE nope}
        error {namespace children a b c} {wrong # args: should be "namespace children ?name? ?pattern?"} {TCL WRONGARGS}
    }

    subcommand parent {
        synopsis {namespace parent ?NS?}
        summary {Gives the namespace that has a namespace in it.}
        description {Gives the full name of the namespace around NS, the current namespace by default. The global namespace has no parent: its parent is an empty string. A NS that does not exist is an error.}
        returns {A full namespace name, or an empty string for `::`.}
        see {{namespace children} {namespace qualifiers}}
        argument NS {
            type {namespace name}
            default {the current namespace}
            optional
            summary {The namespace.}
        }
        example {
            namespace eval a::b::c {}
            namespace parent ::a::b::c
        } ::a::b
        example {namespace parent a} ::
        example {namespace parent} {}
        example {namespace eval a::b {namespace parent}} ::a
        error {namespace parent nope} {namespace "nope" not found in "::"} {TCL LOOKUP NAMESPACE nope}
        error {namespace parent a b} {wrong # args: should be "namespace parent ?name?"} {TCL WRONGARGS}
    }

    subcommand exists {
        synopsis {namespace exists NS}
        summary {Tells if a namespace exists.}
        description {Gives 1 when the namespace NS exists, and 0 when it does not. A relative NS is read from the current namespace. `::` and an empty string are the global namespace.}
        returns {1 or 0.}
        see {{namespace children} {info exists}}
        argument NS {
            type {namespace name}
            summary {The namespace.}
        }
        example {
            namespace eval a {}
            namespace exists a
        } 1
        example {namespace exists nope} 0
        example {namespace exists ::} 1
        error {namespace exists} {wrong # args: should be "namespace exists name"} {TCL WRONGARGS}
    }

    subcommand delete {
        synopsis {namespace delete ?NS ...?}
        summary {Removes namespaces with their commands, variables, and namespaces.}
        description {Removes each NS, with each command, variable, and namespace in it. With no NS it does nothing. A NS that does not exist is an error, and the namespaces before it in the call are already gone. A coroutine with its command in NS ends. A NS that a proc, a method, or a coroutine still runs in has no name from then on, and its commands and variables stay for that code until the last one returns. Unlike Tcl, a command that this code makes with the full name of NS ends with NS, and after a script makes a namespace of the same name, this code finds the new commands.}
        returns {An empty string.}
        see {{namespace eval} {namespace exists}}
        argument NS {
            type {namespace name}
            repeats
            optional
            summary {A namespace to remove.}
        }
        example {
            namespace eval d1 {proc f {} {}; variable v 1}
            namespace delete d1
            list [namespace exists d1] [info commands d1::f]
        } {0 {}}
        example {
            namespace eval d4::in {}
            namespace delete d4
            namespace exists d4::in
        } 0 -note {The namespaces in d4 go with it.}
        example {namespace delete} {}
        error {namespace delete nope} {unknown namespace "nope" in namespace delete command} {TCL LOOKUP NAMESPACE nope}
    }

    subcommand export {
        synopsis {namespace export ?-clear? ?PATTERN ...?}
        summary {Sets the commands of the current namespace that other code can import.}
        description {
            Adds each PATTERN to the export list of the current namespace. A PATTERN is a glob pattern of command names, with no namespace in it. `namespace import` imports only the exported commands, and an ensemble with no `-subcommands` and no `-map` has the exported commands as its subcommands.

            `-clear` empties the list before it adds the patterns. With no PATTERN and no `-clear`, it gives the export list.
        }
        returns {The export list with no PATTERN, or an empty string.}
        see {{namespace import} {namespace ensemble}}
        argument PATTERN {
            type {glob pattern}
            repeats
            optional
            summary {The names of commands to export.}
        }
        example {
            namespace eval m {
                proc add {a b} {expr {$a + $b}}
                proc sub {a b} {expr {$a - $b}}
                namespace export add sub
            }
            namespace eval m {namespace export}
        } {add sub}
        example {namespace eval m2 {namespace export a*; namespace export b*; namespace export}} {a* b*}
        error {namespace eval m {namespace export ::x::y}} {invalid export pattern "::x::y": pattern can't specify a namespace} {TCL EXPORT INVALID}
        option -clear {
            type flag
            summary {Empties the export list before it adds the patterns.}
            description {With `-clear`, the export list is only the patterns of this call. `namespace export -clear` with no PATTERN empties the list.}
            example {namespace eval m {namespace export -clear s*; namespace export}} s*
            example {namespace eval m {namespace export -clear; namespace export}} {}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand import {
        synopsis {namespace import ?-force? ?PATTERN ...?}
        summary {Makes exported commands of other namespaces callable in the current namespace by their short names.}
        description {
            Each PATTERN is a name with a namespace, such as `::m::add` or `m::*`. The last part is a glob pattern. For each exported command of that namespace that matches, `namespace import` makes a command of the same short name in the current namespace that calls it. A command that is not exported is not imported, and gives no error.

            A command of the same name that is already in the current namespace is an error, unless `-force`. With no PATTERN, it gives the names of the imported commands of the current namespace.
        }
        returns {An empty string, or the imported commands with no PATTERN.}
        see {{namespace export} {namespace forget} {namespace origin}}
        argument PATTERN {
            type {qualified glob pattern}
            repeats
            optional
            summary {The namespace and the names of the commands to import.}
        }
        example {
            namespace eval m {proc add {a b} {expr {$a + $b}}; proc _priv {} {}; namespace export add}
            namespace eval app {namespace import ::m::add; add 1 2}
        } 3
        example {namespace eval app {namespace origin add}} ::m::add
        example {namespace eval app {namespace import ::m::_priv; info commands _priv}} {} -note {_priv is not exported.}
        error {namespace import nope::*} {unknown namespace in import pattern "nope::*"} {TCL LOOKUP NAMESPACE nope::*}
        error {namespace eval app {proc mine {} {}}; namespace eval m {proc mine {} {}; namespace export mine}; namespace eval app {namespace import ::m::mine}} {can't import command "mine": already exists} {TCL IMPORT OVERWRITE}
        option -force {
            type flag
            summary {Replaces a command of the same name.}
            description {With `-force`, an imported command replaces a command of the same short name in the current namespace.}
            example {
                namespace eval app {proc add {} {return mine}; namespace import -force ::m::add; add 2 2}
            } 4
            noerrors {A flag has no value to check.}
        }
    }

    subcommand forget {
        synopsis {namespace forget ?PATTERN ...?}
        summary {Removes imported commands.}
        description {Each PATTERN is a name with a namespace, as for `namespace import`. It removes each command of the current namespace that was imported from that namespace and matches the pattern. The command of the other namespace stays. A command that is not imported stays. A namespace that does not exist is an error.}
        returns {An empty string.}
        see {{namespace import}}
        argument PATTERN {
            type {qualified glob pattern}
            repeats
            optional
            summary {The namespace and the names of the imported commands to remove.}
        }
        example {
            namespace eval m {proc add {a b} {expr {$a + $b}}; namespace export add}
            namespace eval app {namespace import ::m::add; namespace forget ::m::add; info commands add}
        } {}
        example {info commands ::m::add} ::m::add
        example {namespace forget} {}
        error {namespace forget nope::x} {unknown namespace in namespace forget pattern "nope::x"} {TCL LOOKUP NAMESPACE nope::x}
    }

    subcommand ensemble {
        synopsis {namespace ensemble create ?OPTION VALUE ...?}
        synopsis {namespace ensemble configure COMMAND ?OPTION? ?VALUE ...?}
        synopsis {namespace ensemble exists COMMAND}
        summary {Makes and configures an ensemble: a command whose subcommands are commands of a namespace.}
        description {
            An ensemble is a command whose first argument names a subcommand. Each subcommand is a command, such as a proc of a namespace.

            The commands of Tcl with subcommands, such as `dict`, `string`, `info`, `array`, `binary`, `chan`, `clock`, `encoding`, `file`, and `namespace`, are ensembles with the map of the Tcl release in use, as in tclsh: `::dict` maps `get` to `::tcl::dict::get`, and each target is a command of its own. A script can add a subcommand: write a proc such as `::tcl::dict::getwithdefault`, and give `-map` the old map with the new pair. After a change of an option of one of these ensembles, the scripts of the interpreter run with no inlined commands in the bytecode, so they are slower.

            `namespace ensemble create` makes the ensemble of the current namespace. Its command has the name of the namespace, unless `-command`. With no `-subcommands` and no `-map`, its subcommands are the exported commands of the namespace, and the list follows a later change of the exports. A unique prefix of a subcommand is the subcommand, unless `-prefixes 0`.

            `namespace ensemble configure COMMAND` gives each option and its value as a dictionary. With one OPTION it gives its value, and with pairs of an OPTION and a VALUE it sets them. `namespace ensemble exists COMMAND` gives 1 when COMMAND is an ensemble, and 0 when it is not.
        }
        returns {The name of the ensemble for `create`, the options or a value for `configure`, and 1 or 0 for `exists`.}
        see {{namespace export} {namespace eval}}
        example {
            namespace eval jot {proc add {} {return added}; proc list2 {} {return l}; namespace export add list2; namespace ensemble create}
            jot add
        } added
        example {jot l} l -note {A unique prefix of a subcommand.}
        example {namespace ensemble exists jot} 1
        example {namespace ensemble exists set} 0
        example {namespace ensemble exists dict} 1
        example {namespace ensemble configure dict -namespace} ::tcl::dict
        example {::tcl::string::toupper abc} ABC
        example {namespace ensemble configure jot} {-map {} -namespace ::jot -parameters {} -prefixes 1 -subcommands {} -unknown {}}
        example {namespace ensemble configure jot -namespace} ::jot
        error {jot nope} {unknown or ambiguous subcommand "nope": must be add, or list2} {TCL LOOKUP SUBCOMMAND nope}
        error {jot} {wrong # args: should be "jot subcommand ?arg ...?"} {TCL WRONGARGS}
        error {namespace ensemble bogus} {bad subcommand "bogus": must be configure, create, or exists} {TCL LOOKUP INDEX subcommand bogus}
        error {namespace ensemble configure nope} {unknown command "nope"} {TCL LOOKUP COMMAND nope}
        error {namespace ensemble configure jot -bogus} {bad option "-bogus": must be -map, -namespace, -parameters, -prefixes, -subcommands, or -unknown} {TCL LOOKUP INDEX option -bogus}
        error {namespace ensemble exists} {wrong # args: should be "namespace ensemble exists cmdname"} {TCL WRONGARGS}
        option -command {
            value NAME
            type {command name}
            default {the name of the namespace}
            summary {The name of the command of the ensemble, for create.}
            description {With `create`, the ensemble gets the command NAME in place of the name of the namespace.}
            example {
                namespace eval e2 {proc a {} {return A}; namespace ensemble create -command ::e2cmd -subcommands a}
                e2cmd a
            } A
            error {namespace ensemble create -bogus x} {bad option "-bogus": must be -command, -map, -parameters, -prefixes, -subcommands, or -unknown} {TCL LOOKUP INDEX option -bogus}
        }
        option -subcommands {
            value LIST
            type {list of names}
            summary {The subcommands, in place of the exported commands.}
            description {Each name of LIST is a subcommand, and it calls the command of the same name in the namespace of the ensemble, exported or not. An empty LIST means the exported commands, or the keys of `-map`.}
            example {
                namespace eval e8 {proc a {} {return A}; proc b {} {return B}; namespace ensemble create -subcommands {a}}
                e8 a
            } A
            error {e8 b} {unknown or ambiguous subcommand "b": must be a} {TCL LOOKUP SUBCOMMAND b}
        }
        option -map {
            value DICT
            type dict
            summary {Maps each subcommand name to a command prefix.}
            description {Each key of DICT is a subcommand, and its value is the command prefix that it calls, with the other words of the call after it. With `-map` and no `-subcommands`, the subcommands are the keys of DICT. A command name with no `::` gets the namespace that is current at the `create` or `configure`.}
            example {
                namespace eval e3 {proc x {} {return X}; namespace ensemble create -map {y ::e3::x}}
                e3 y
            } X
            example {
                namespace eval e9 {namespace ensemble create -map {up {::string toupper}}}
                e9 up abc
            } ABC
            error {e9 down abc} {unknown or ambiguous subcommand "down": must be up} {TCL LOOKUP SUBCOMMAND down}
        }
        option -prefixes {
            value BOOLEAN
            type boolean
            default 1
            summary {Lets a unique prefix of a subcommand name stand for it.}
            description {With a false value, a call must give the whole name of the subcommand.}
            example {
                namespace eval e4 {proc go {} {return G}; namespace export go; namespace ensemble create -prefixes 0}
                e4 go
            } G
            error {e4 g} {unknown subcommand "g": must be go} {TCL LOOKUP SUBCOMMAND g}
        }
        option -parameters {
            value LIST
            type {list of names}
            summary {Names of arguments that come before the subcommand name.}
            description {Each name of LIST is one word of the call before the subcommand name. Those words go to the subcommand as its first arguments.}
            example {
                namespace eval e6 {proc p {x} {return $x}; namespace export p; namespace ensemble create -parameters {x}}
                e6 val p
            } val
            error {e6} {wrong # args: should be "e6 x subcommand ?arg ...?"} {TCL WRONGARGS}
        }
        option -unknown {
            value PREFIX
            type {command prefix}
            summary {A handler for a subcommand name that is not known.}
            description {For a call with a name that is not a subcommand, the ensemble calls PREFIX with the name of the ensemble as the call wrote it, the name, and the other words. The handler gives a list: a command prefix to run with the words of the call after the name.}
            example {
                namespace eval e5 {namespace export *; proc one {} {return 1}; namespace ensemble create -unknown {apply {{ens sub args} {list ::e5::one}}}}
                e5 zzz
            } 1
            example {
                namespace eval e10 {proc all {args} {return $args}; namespace ensemble create -subcommands all -unknown {apply {{ens sub args} {list ::e10::all $sub}}}}
                e10 zzz q r
            } {zzz q r} -note {The handler puts the name back as the first word of the call of all.}
            noerrors {Each command prefix is a valid handler.}
        }
        option -namespace {
            value NS
            type {namespace name}
            summary {The namespace of the ensemble, for configure only.}
            description {Gives the namespace that the ensemble belongs to: the current namespace of `create`. The option is read-only, and `create` does not take it.}
            example {
                namespace eval e7 {namespace export a; proc a {} {return a}; namespace ensemble create}
                namespace ensemble configure e7 -namespace
            } ::e7
            error {namespace ensemble configure e7 -namespace ::} {option -namespace is read-only} {TCL ENSEMBLE READ_ONLY}
        }
    }

    subcommand path {
        synopsis {namespace path ?LIST?}
        summary {Gives or sets the namespaces where a command name is looked up after the current one.}
        description {
            Sets the path of the current namespace to LIST. A command name with no `::` is looked up in the current namespace, then in each namespace of the path in order, and then in the global namespace. A relative name in LIST is read from the current namespace, and each namespace must exist.

            With no LIST it gives the path, as full names. An empty LIST clears the path.
        }
        returns {The path with no LIST, or an empty string.}
        see {{namespace import} {namespace which}}
        argument LIST {
            type {list of namespace names}
            optional
            summary {The new path.}
        }
        example {
            namespace eval lib {proc helper {} {return lib}}
            namespace eval app {namespace path ::lib; helper}
        } lib
        example {namespace eval app {namespace path}} ::lib
        example {namespace eval app {namespace path {}; namespace path}} {}
        error {namespace eval app {namespace path nope}} {namespace "nope" not found in "::app"} {TCL LOOKUP NAMESPACE nope}
        error {namespace path a b} {wrong # args: should be "namespace path ?pathList?"} {TCL WRONGARGS}
    }

    subcommand which {
        synopsis {namespace which ?-command? ?-variable? NAME}
        summary {Gives the full name of a command or a variable.}
        description {Looks up NAME from the current namespace with the rules of a call, and gives the full name of the command it finds, or an empty string. With `-variable`, it looks up a variable in place of a command. `-command` is the default. Only one of the two flags can be given.}
        returns {A full name, or an empty string when NAME is not found.}
        see {{namespace origin} {info commands} {info exists}}
        argument NAME {
            type {command or variable name}
            summary {The name to look up.}
        }
        example {namespace which set} ::set
        example {namespace which nosuch} {}
        example {
            namespace eval wv {proc f {} {}}
            namespace eval wv {namespace which f}
        } ::wv::f
        error {namespace which} {wrong # args: should be "namespace which ?-command? ?-variable? name"} {TCL WRONGARGS}
        error {namespace which -command -variable x} {wrong # args: should be "namespace which ?-command? ?-variable? name"} {TCL WRONGARGS}
        option -command {
            type flag
            summary {Looks up a command; the default.}
            description {NAME is the name of a command.}
            example {namespace which -command set} ::set
            error {namespace which -bogus x} {wrong # args: should be "namespace which ?-command? ?-variable? name"} {TCL WRONGARGS}
        }
        option -variable {
            type flag
            summary {Looks up a variable.}
            description {NAME is the name of a variable. In a namespace, a name with no `::` is a variable of that namespace, or of the global namespace when the namespace has none.}
            example {
                set gv 1
                namespace which -variable gv
            } ::gv
            example {
                namespace eval wv {variable x 1}
                namespace eval wv {namespace which -variable x}
            } ::wv::x
            example {namespace which -variable nosuchv} {}
            noerrors {A NAME that is not found gives an empty string.}
        }
    }

    subcommand origin {
        synopsis {namespace origin COMMAND}
        summary {Gives the full name of the command that an imported command calls.}
        description {Looks up COMMAND from the current namespace. When it is an imported command, it gives the full name of the command in the namespace it comes from, with each import of an import followed. For another command, it gives the full name of COMMAND.}
        returns {A full command name.}
        see {{namespace import} {namespace which}}
        argument COMMAND {
            type {command name}
            summary {The command.}
        }
        example {
            namespace eval m {proc add {} {}; namespace export add}
            namespace eval imp {namespace import ::m::add}
            namespace eval imp {namespace origin add}
        } ::m::add
        example {namespace eval imp {namespace which add}} ::imp::add -note {which gives the name of the import itself.}
        example {namespace origin set} ::set
        error {namespace origin nosuch} {invalid command name "nosuch"} {TCL LOOKUP COMMAND nosuch}
        error {namespace origin} {wrong # args: should be "namespace origin name"} {TCL WRONGARGS}
    }

    subcommand qualifiers {
        synopsis {namespace qualifiers STRING}
        summary {Gives the part of a name before its last ::.}
        description {Gives the text of STRING before the last `::`, the namespace part of a name. A name with no `::`, or with only a `::` at the start, gives an empty string. It reads the text only: the namespace need not exist.}
        returns {The namespace part of the name, or an empty string.}
        see {{namespace tail} {namespace parent}}
        argument STRING {
            type string
            summary {A name.}
        }
        example {namespace qualifiers ::a::b::c} ::a::b
        example {namespace qualifiers a::b} a
        example {namespace qualifiers ::a} {}
        example {namespace qualifiers a} {}
        error {namespace qualifiers} {wrong # args: should be "namespace qualifiers string"} {TCL WRONGARGS}
    }

    subcommand tail {
        synopsis {namespace tail STRING}
        summary {Gives the part of a name after its last ::.}
        description {Gives the text of STRING after the last `::`, the short name. A name with no `::` gives the whole name, and a name that ends with `::` gives an empty string. It reads the text only.}
        returns {The short name.}
        see {{namespace qualifiers}}
        argument STRING {
            type string
            summary {A name.}
        }
        example {namespace tail ::a::b::c} c
        example {namespace tail a} a
        example {namespace tail ::} {}
        error {namespace tail} {wrong # args: should be "namespace tail string"} {TCL WRONGARGS}
    }

    subcommand code {
        synopsis {namespace code SCRIPT}
        summary {Gives a script that runs in the current namespace from each place.}
        description {
            Gives the command prefix `::namespace inscope NS SCRIPT`, with NS the current namespace. The prefix runs SCRIPT in NS from each place, so it is the form of a callback that a proc of NS gives to other code, such as a trace or a command of the event loop.

            Words after the prefix go after SCRIPT as more words of its command.
        }
        returns {The script `::namespace inscope NS SCRIPT`.}
        see {{namespace inscope} apply}
        argument SCRIPT {
            type script
            summary {The script of the callback.}
        }
        example {
            namespace eval cb {variable n 0; proc bump {} {variable n; incr n}}
            namespace eval cb {namespace code bump}
        } {::namespace inscope ::cb bump}
        example {
            set s [namespace eval cb {namespace code bump}]
            eval $s
            eval $s
        } 2 -note {bump is found in ::cb from the global scope.}
        example {
            set s [namespace eval cb {namespace code {list x}}]
            {*}$s y z
        } {x y z} -note {The words y and z go after the script.}
        error {namespace code} {wrong # args: should be "namespace code arg"} {TCL WRONGARGS}
    }

    subcommand inscope {
        synopsis {namespace inscope NS SCRIPT ?ARG ...?}
        summary {Runs a script in a namespace with more words; the form that namespace code makes.}
        description {Runs SCRIPT in the namespace NS with each ARG as one more word of its command, kept as list elements. NS must exist. `namespace code` makes this form, and code seldom calls it by hand.}
        returns {The result of the script.}
        see {{namespace code} {namespace eval}}
        argument NS {
            type {namespace name}
            summary {The namespace, which must exist.}
        }
        argument SCRIPT {
            type script
            summary {The script.}
        }
        argument ARG {
            type string
            repeats
            optional
            summary {A word to put after SCRIPT.}
        }
        example {
            namespace eval cb {variable n 2}
            namespace inscope ::cb {set n}
        } 2
        example {namespace inscope ::cb {list a} {b c} d} {a {b c} d}
        error {namespace inscope nope {set x}} {namespace "nope" not found in "::"} {TCL LOOKUP NAMESPACE nope}
        error {namespace inscope} {wrong # args: should be "namespace inscope name arg ?arg...?"} {TCL WRONGARGS}
    }

    subcommand upvar {
        synopsis {namespace upvar NS OTHERVAR MYVAR ?OTHERVAR MYVAR ...?}
        summary {Links local names to variables of a namespace.}
        description {For each pair, makes the local name MYVAR a link to the variable OTHERVAR of the namespace NS, as `upvar` does for a caller. A read or a write of MYVAR reads or writes the variable of NS. The variable need not exist yet.}
        returns {An empty string.}
        see {upvar variable global}
        argument NS {
            type {namespace name}
            summary {The namespace of the variables.}
        }
        argument OTHERVAR {
            type {variable name}
            repeats
            summary {A variable of NS.}
        }
        argument MYVAR {
            type {variable name}
            repeats
            summary {The local name of the link.}
        }
        example {
            namespace eval cb {variable n 3}
            proc pu {} {namespace upvar ::cb n local; incr local}
            pu
            set cb::n
        } 4
        error {namespace upvar cb n} {wrong # args: should be "namespace upvar ns ?otherVar myVar ...?"} {TCL WRONGARGS}
    }

    subcommand unknown {
        synopsis {namespace unknown ?PREFIX?}
        summary {Gives or sets the handler of a command name that is not found in the current namespace.}
        description {
            Sets the handler of the current namespace to the command prefix PREFIX. For a command name that a script in the namespace does not find, ztcl calls PREFIX with the words of the call in place of the global `unknown`. An empty PREFIX goes back to the default.

            With no PREFIX, it gives the handler. The global namespace has `::unknown` by default, and another namespace an empty string, which means the handler of the global namespace.
        }
        returns {The handler with no PREFIX, or an empty string.}
        see {unknown {namespace ensemble}}
        argument PREFIX {
            type {command prefix}
            optional
            summary {The new handler.}
        }
        example {namespace unknown} ::unknown
        example {namespace eval uk {namespace unknown}} {}
        example {
            namespace eval uk {namespace unknown {apply {{args} {return "uk: $args"}}}; zz 1}
        } {uk: zz 1}
        error {namespace unknown a b} {wrong # args: should be "namespace unknown ?script?"} {TCL WRONGARGS}
    }
}
