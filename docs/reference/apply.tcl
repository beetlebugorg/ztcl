# The command reference: apply. The format is in
# docs/dev/reference-format.md.

command apply {
    area control
    since 1.0.0-beta.1
    synopsis {apply LAMBDA ?ARG ...?}
    summary {Runs a lambda: a list of argument names and a body, with no command name.}
    description {
        Runs LAMBDA as a proc with no name. LAMBDA is a list of two or three elements: the argument names, the body, and a namespace. The argument names have the form of the arguments of `proc`: a name, a pair `{name default}`, and `args` at the end for each extra word.

        The body runs in a new local scope, as the body of a proc: a variable of the caller or of the global scope is not visible with no `upvar` or `global`. `return` ends the body. With a namespace, the body runs in that namespace, and the name is from the global namespace. With no namespace, it runs in the global namespace.

        A lambda is a value, so a variable or a list can hold it, and a callback can be a command prefix such as `apply {{x} {...}}`.
    }
    returns {The result of the body.}
    see {proc lmap uplevel {namespace code}}
    argument LAMBDA {
        type {list: arguments, body, ?namespace?}
        summary {The argument names, the body, and an optional namespace.}
    }
    argument ARG {
        type string
        repeats
        optional
        summary {A value for the next argument name of LAMBDA.}
    }
    example {apply {{x y} {expr {$x + $y}}} 2 3} 5
    example {apply {{x {y 10}} {expr {$x + $y}}} 2} 12
    example {apply {{args} {llength $args}} a b c} 3
    example {
        set double {{n} {expr {$n * 2}}}
        lmap v {1 2 3} {apply $double $v}
    } {2 4 6}
    example {
        namespace eval m {}
        apply {{} {namespace current} m}
    } ::m
    example {
        set g 9
        apply {{} {info exists g}}
    } 0 -note {The body has its own scope.}
    error {apply} {wrong # args: should be "apply lambdaExpr ?arg ...?"} {TCL WRONGARGS}
    error {apply {{x} {set x}}} {wrong # args: should be "apply lambdaExpr x"} {TCL WRONGARGS}
    error {apply {{x {y 2}} {list $x $y}}} {wrong # args: should be "apply lambdaExpr x ?y?"} {TCL WRONGARGS}
    error {apply {a b c d}} {can't interpret "a b c d" as a lambda expression} NONE
    error {apply {{x} {set x} nope::ns} 1} {namespace "::nope::ns" not found} {TCL LOOKUP NAMESPACE ::nope::ns}
    error {apply {{{}} {}} 1} {argument with no name} {TCL OPERATION PROC FORMALARGUMENTFORMAT}
}
