# The command reference: subst. The format is in
# docs/dev/reference-format.md.

command subst {
    area strings
    since 1.0.0-beta.1
    synopsis {subst ?-nobackslashes? ?-nocommands? ?-novariables? STRING}
    synopsis {subst ?-backslashes? ?-commands? ?-variables? STRING}
    summary {Does the substitutions of the Tcl parser on a string.}
    description {
        Does on STRING the three substitutions of the Tcl parser, and gives the result: a `$name` or `${name}` is the value of the variable, a `[script]` is the result of the script, and a backslash sequence such as `\t` is its character. The other characters stay as they are: quotes, braces, and white space have no meaning, and STRING is not split into words.

        The variables and the commands run in the scope of the caller of `subst`. A `$` with no name after it stays a `$`.

        A `break` in a command ends the substitution, and the result is the text before that command. A `continue` gives an empty string in place of its command. A `return` gives its value in place of its command. An error stops `subst` with that error.

        The options turn substitutions off or on. In both releases `-nobackslashes`, `-nocommands`, and `-novariables` each turn one substitution off. In Tcl 9.1 `-backslashes`, `-commands`, and `-variables` instead give the substitutions to do: with one of them, only the substitutions that they name are done. An option of the first group with an option of the second group is an error. A unique prefix of an option is the option.

        `subst` runs each command in brackets, so use it only on text that you trust, or with `-nocommands`.
    }
    returns {STRING after the substitutions.}
    see {format eval {string map} set}
    release {Tcl 9.1 has the options `-backslashes`, `-commands`, and `-variables`. In Tcl 8.6 they are bad options.}
    argument STRING {
        type string
        summary {The text with `$`, `[`, and `\` to substitute.}
    }
    example {set n 3; subst {n is $n}} {n is 3}
    example {subst {a\tb}} "a\tb"
    example {subst {1 + 2 = [expr {1 + 2}]}} {1 + 2 = 3}
    example {set n 3; subst {"$n" {$n}}} {"3" {3}} -note {Quotes and braces have no meaning.}
    example {subst {a[break]b}} a
    example {subst {a[continue]b}} ab
    example {subst {a[return x]b}} axb
    example {subst {$}} {$}
    example {set n 3; subst {${n}x}} 3x
    error {subst {$nope}} {can't read "nope": no such variable} {TCL LOOKUP VARNAME nope}
    error {subst {[error boom]}} boom NONE
    error {subst {[}} {missing close-bracket} NONE
    error {subst -bogus x} {bad option "-bogus": must be -backslashes, -commands, -variables, -nobackslashes, -nocommands, or -novariables} {TCL LOOKUP INDEX option -bogus} -tcl 9.1
    error {subst -bogus x} {bad option "-bogus": must be -nobackslashes, -nocommands, or -novariables} {TCL LOOKUP INDEX option} -tcl 8.6
    error {subst} {wrong # args: should be "subst ?-backslashes? ?-commands? ?-variables? ?-nobackslashes? ?-nocommands? ?-novariables? string"} {TCL WRONGARGS} -tcl 9.1
    error {subst} {wrong # args: should be "subst ?-nobackslashes? ?-nocommands? ?-novariables? string"} {TCL WRONGARGS} -tcl 8.6

    option -nobackslashes {
        type flag
        summary {Leaves each backslash sequence as it is.}
        description {With `-nobackslashes`, a backslash and the character after it stay in the result. The variables and the commands are still substituted.}
        example {set n 3; subst -nobackslashes {a\tb $n}} {a\tb 3}
        noerrors {A flag has no value to check.}
    }
    option -nocommands {
        type flag
        summary {Leaves each command in brackets as it is.}
        description {With `-nocommands`, a `[` is a plain character, so no command runs. The variables and the backslashes are still substituted. A read of a variable with a trace still runs the trace.}
        example {subst -nocommands {[x] $tcl_platform(engine)}} {[x] ztcl}
        example {subst -noc {[x]}} {[x]} -note {A unique prefix is the option.}
        noerrors {A flag has no value to check.}
    }
    option -novariables {
        type flag
        summary {Leaves each variable as it is.}
        description {With `-novariables`, a `$` is a plain character. The commands and the backslashes are still substituted.}
        example {set n 3; subst -novariables {$n [string length ab]}} {$n 2}
        noerrors {A flag has no value to check.}
    }
    option -backslashes {
        type flag
        tcl 9.1
        summary {Does the backslash substitution, and with the other options of its group only the ones that they name.}
        description {With one or more of `-backslashes`, `-commands`, and `-variables`, `subst` does only the substitutions that they name. `-backslashes` alone does only the backslash sequences.}
        example {set n 3; subst -backslashes {a\tb $n [x]}} "a\tb \$n \[x\]"
        error {subst -backslashes -nocommands x} {cannot combine positive and negative options} NONE
    }
    option -commands {
        type flag
        tcl 9.1
        summary {Does the command substitution, and with the other options of its group only the ones that they name.}
        description {With `-commands` and no other option of its group, `subst` runs the commands in brackets and leaves the variables and the backslashes as they are.}
        example {set n 3; subst -commands {a\tb $n [string length ab]}} {a\tb $n 2}
        error {subst -commands -novariables x} {cannot combine positive and negative options} NONE
    }
    option -variables {
        type flag
        tcl 9.1
        summary {Does the variable substitution, and with the other options of its group only the ones that they name.}
        description {With `-variables` and no other option of its group, `subst` substitutes the variables and leaves the commands and the backslashes as they are.}
        example {set n 3; subst -variables {a\tb $n [x]}} {a\tb 3 [x]}
        example {set n 3; subst -variables -commands {$n [string length ab] \t}} {3 2 \t}
        error {subst -variables -novariables {$n}} {cannot combine positive and negative options} NONE
    }
}
