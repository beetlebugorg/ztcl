# The command reference: set. The format is in
# docs/dev/reference-format.md.

command set {
    area variables
    since 1.0.0-beta.1
    synopsis {set VARNAME ?VALUE?}
    summary {Sets a variable, or gives its value.}
    description {
        With VALUE, sets the variable VARNAME to VALUE, and makes the variable when it does not exist. With no VALUE, gives the value of the variable. A read of a variable that does not exist is an error.

        A VARNAME of the form `name(key)` is the element `key` of the array `name`. A write of an element makes the array. A name with `::` is a variable of that namespace, and the namespace must exist. A name with no `::` is a local variable in a proc, and a variable of the current namespace outside a proc.

        `$name` is the short form of `set name` for a name of letters, digits, `_`, and `::`. A name with other characters, such as a space, needs `set` or the form `${name}`.

        A trace of the variable runs on each read and write.
    }
    returns {The value of the variable.}
    see {unset append incr {info exists} array variable upvar}
    argument VARNAME {
        type {variable name}
        summary {The name of a variable, or `name(key)` for an element of an array.}
    }
    argument VALUE {
        type string
        optional
        summary {The new value.}
    }
    example {set note "buy milk"} {buy milk}
    example {set note} {buy milk}
    example {
        set arr(k) 1
        set arr(k)
    } 1
    example {
        set {a b} 1
        set {a b}
    } 1 -note {A name with a space.}
    example {set ::g 3} 3
    example {set x ""} {}
    error {set nope} {can't read "nope": no such variable} {TCL LOOKUP VARNAME nope}
    error {set arr} {can't read "arr": variable is array} {TCL READ VARNAME}
    error {set arr(none)} {can't read "arr(none)": no such element in array} {TCL READ VARNAME}
    error {set note(x) 1} {can't set "note(x)": variable isn't array} {TCL LOOKUP VARNAME note}
    error {set arr 5} {can't set "arr": variable is array} {TCL WRITE VARNAME}
    error {set nons::v 1} {can't set "nons::v": parent namespace doesn't exist} {TCL LOOKUP VARNAME nons::v}
    error {set a b c} {wrong # args: should be "set varName ?newValue?"} {TCL WRONGARGS}
}
