# The command reference: eval. The format is in
# docs/dev/reference-format.md.

command eval {
    area control
    since 1.0.0-beta.1
    synopsis {eval ARG ?ARG ...?}
    summary {Joins its arguments into a script and runs it.}
    description {
        Joins the ARG words as `concat` does: it trims the white space at the ends of each one and puts one space between them. Then it runs the result as a script in the current scope, and gives the result of the script.

        The text of each value runs as code, so a value with a space or a bracket splits into words or runs a command. Build the script with `list` so that each value stays one word. To call a command with the elements of a list as its arguments, `{*}` is the simpler form: `lappend l {*}$items`.

        An error in the script is the error of `eval`. `return`, `break`, and `continue` in the script go on to the code around `eval`.
    }
    returns {The result of the script.}
    see {uplevel concat list apply subst}
    argument ARG {
        type string
        repeats
        summary {A part of the script.}
    }
    example {eval [list set z "a b"]} {a b} -note {list keeps "a b" one word.}
    example {eval {set y 2}} 2
    example {eval set x 1} 1
    example {eval {lappend l} {a b} c} {a b c} -note {concat joins the words, so the list {a b} gives two elements.}
    example {eval {}} {}
    example {
        proc f {} {set loc 5; eval {set loc}}
        f
    } 5 -note {The script runs in the scope of f.}
    error {eval} {wrong # args: should be "eval arg ?arg ...?"} {TCL WRONGARGS}
    error {eval set w "a b"} {wrong # args: should be "set varName ?newValue?"} {TCL WRONGARGS} -note {The value "a b" splits into two words.}
    error {eval {error boom}} boom NONE
    error "eval \"set a \{\"" {missing close-brace} NONE
}
