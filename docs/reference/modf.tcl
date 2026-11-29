# The command reference: modf. The format is in
# docs/dev/reference-format.md.

command modf {
    area math
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {modf NUMBER}
    summary {Splits a double into its integer part and its fraction part, as a list.}
    description {
        Gives a list of two floats: the integer part of NUMBER, cut toward zero, and the fraction part. The two parts add up to NUMBER, and both have the sign of NUMBER.

        `Inf` gives `Inf 0.0`, and `-Inf` gives `-Inf -0.0`. NaN is an error. An integer argument gives its value as a float and `0.0`.

        The command is in Tcl 9.1 only.
    }
    returns {A list of two floats: the integer part and the fraction part.}
    see {{tcl::mathfunc trunc} {tcl::mathfunc entier} frexp}
    argument NUMBER {
        type number
        summary {An integer or a float.}
    }
    example {modf 2.5} {2.0 0.5}
    example {modf -2.5} {-2.0 -0.5}
    example {modf 3} {3.0 0.0}
    example {modf -Inf} {-Inf -0.0}
    error {modf NaN} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    error {modf x} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    error {modf} {wrong # args: should be "modf floatValue"} {TCL WRONGARGS}
}
