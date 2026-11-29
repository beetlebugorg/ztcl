# The command reference: proc. The format is in
# docs/dev/reference-format.md.

command proc {
    area procs
    since 1.0.0-beta.1
    synopsis {proc NAME ARGS BODY}
    summary {Makes a command from a script with named arguments.}
    description {
        Makes the command NAME. A call of NAME runs BODY in a new local scope, with a local variable for each argument name of ARGS set to the word of the call.

        ARGS is a list. Each element is a name, or a pair `{name default}`: an argument with a default value can be left out of the call. When the last name is `args`, it gets a list of each extra word of the call, or an empty list. A call with too few or too many words is an error that gives the form of the call.

        The result of a call is the value of `return`, or the result of the last command of BODY. A BODY that is empty gives an empty string. A variable of the global scope or of a namespace is not visible in BODY with no `global`, `variable`, or `upvar`.

        A NAME with `::` makes the command in that namespace, and BODY runs in that namespace. With no `::`, the command goes in the current namespace. A proc of the same name replaces the earlier command, and an empty NAME is valid. `proc` gives an empty string.
    }
    returns {An empty string.}
    see {apply return rename uplevel upvar {info args} {info body}}
    difference {A NAME in a namespace that does not exist makes the namespace. Tcl 8.6 gives the error `can't create procedure "NAME": unknown namespace`.}
    argument NAME {
        type {command name}
        summary {The name of the new command, with `::` for a namespace.}
    }
    argument ARGS {
        type list
        summary {The argument names: each a name or a pair of a name and a default, and `args` last for the extra words.}
    }
    argument BODY {
        type script
        summary {The script that runs for each call.}
    }
    example {
        proc greet {who {word Hello}} {return "$word, $who"}
        greet Ada
    } {Hello, Ada}
    example {greet Ada Hi} {Hi, Ada}
    example {
        proc sum {args} {tcl::mathop::+ {*}$args}
        sum 1 2 3
    } 6
    example {
        proc d {{a 1} b} {list $a $b}
        d 5 6
    } {5 6} -note {A default before a name with no default: the call must give both.}
    example {
        proc r {} {set x 5}
        r
    } 5 -note {The result of the last command.}
    example {
        namespace eval ns {}
        proc ns::f {} {namespace current}
        ns::f
    } ::ns
    example {
        set g 1
        proc pg {} {info exists g}
        pg
    } 0 -note {BODY does not see the global g.}
    error {greet} {wrong # args: should be "greet who ?word?"} {TCL WRONGARGS}
    error {greet a b c} {wrong # args: should be "greet who ?word?"} {TCL WRONGARGS}
    error {sum2} {invalid command name "sum2"} {TCL LOOKUP COMMAND sum2}
    error {proc s {a args} {}; s} {wrong # args: should be "s a ?arg ...?"} {TCL WRONGARGS}
    error {proc a b} {wrong # args: should be "proc name args body"} {TCL WRONGARGS}
    error {proc a {{}} {}} {argument with no name} NONE
    error {proc a {{x 1 2}} {}} {too many fields in argument specifier "x 1 2"} NONE
}
