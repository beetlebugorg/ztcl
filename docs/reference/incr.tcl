# The command reference: incr. The format is in
# docs/dev/reference-format.md.

command incr {
    area math
    since 1.0.0-beta.1
    synopsis {incr VARNAME ?INCREMENT?}
    summary {Adds an integer to the integer in a variable, and gives the new value.}
    description {
        Adds INCREMENT, or 1 with no INCREMENT, to the value of the variable VARNAME, stores the sum in the variable, and gives it. A negative INCREMENT subtracts. A variable with no value counts as 0, so `incr` makes it.

        The value of the variable and INCREMENT must be integers: a float such as `1.5` is an error. An integer has any size, so `incr` past the largest 64-bit integer gives a larger integer. An integer can be in any form that `expr` reads, such as `0x10` or ` 7 ` with white space around it.

        VARNAME can be an element of an array, such as `count(apple)`, or a variable of a namespace, such as `::total`. A variable that is a whole array is an error.
    }
    returns {The new integer value of the variable.}
    see {set append expr {dict incr} {tcl::mathop arithmetic}}
    release {In Tcl 9.1 an integer can have `_` between its digits, such as `1_000`. In Tcl 8.6 that is an error.}
    argument VARNAME {
        type {variable name}
        summary {The variable to change, made with the value 0 when it has none.}
    }
    argument INCREMENT {
        type integer
        default 1
        optional
        summary {The integer to add, which can be negative.}
    }
    example {set n 5; incr n} 6
    example {set n 5; incr n -2} 3
    example {incr fresh} 1 -note {A variable with no value counts as 0.}
    example {incr total 10; set total} 10
    example {set count(apple) 1; incr count(apple) 4} 5
    example {set big 9223372036854775807; incr big} 9223372036854775808
    example {set hex 0x10; incr hex} 17
    example {set n 1_000; incr n} 1001 -tcl 9.1
    error {set s abc; incr s} {expected integer but got "abc"} {TCL VALUE NUMBER} -tcl 9.1
    error {set s abc; incr s} {expected integer but got "abc"} {TCL VALUE INTEGER} -tcl 8.6
    error {set n 5; incr n 1.5} {expected integer but got "1.5"} {TCL VALUE INTEGER}
    error {set f 1.5; incr f} {expected integer but got "1.5"} {TCL VALUE INTEGER}
    error {incr} {wrong # args: should be "incr varName ?increment?"} {TCL WRONGARGS}
    error {incr a 1 2} {wrong # args: should be "incr varName ?increment?"} {TCL WRONGARGS}
    error {array set z {}; incr z} {can't set "z": variable is array} {TCL WRITE VARNAME}
    error {set n 1_000; incr n} {expected integer but got "1_000"} {TCL VALUE INTEGER} -tcl 8.6
}
