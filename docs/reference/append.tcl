# The command reference: append. The format is in
# docs/dev/reference-format.md.

command append {
    area strings
    since 1.0.0-beta.1
    synopsis {append VARNAME ?VALUE ...?}
    summary {Adds text to the end of the string in a variable.}
    description {
        Adds each VALUE to the end of the value of the variable VARNAME, in order, with no text between them, and gives the new value. A variable that does not exist is made with an empty value first.

        With no VALUE, `append` gives the value of the variable and does not change it, so the variable must exist. VARNAME can name an element of an array, such as `a(x)`, but not a whole array.

        The new value is text. A variable that held a list holds the text of the list with the values after it, so `append` of a list element joins it to the last element. Use `lappend` to add an element to a list.
    }
    returns {The new value of the variable.}
    see {lappend set {string cat} concat}
    argument VARNAME {
        type {variable name}
        summary {The variable to change, made when it does not exist.}
    }
    argument VALUE {
        type string
        optional
        repeats
        summary {A text to add to the end.}
    }
    example {set s buy; append s " " milk} {buy milk}
    example {append fresh a b c} abc -note {A missing variable is made.}
    example {set n 1; append n} 1 -note {With no value, append gives the value.}
    example {append a(x) 1 2; set a(x)} 12
    example {set l {a b}; append l c; list [llength $l] $l} {2 {a bc}} -note {The text c goes at the end of the last element.}
    error {append missing} {can't read "missing": no such variable} {TCL LOOKUP VARNAME missing}
    error {array set arr {}; append arr x} {can't set "arr": variable is array} {TCL WRITE VARNAME}
    error {append} {wrong # args: should be "append varName ?value ...?"} {TCL WRONGARGS}
}
