# The command reference: frexp. The format is in
# docs/dev/reference-format.md.

command frexp {
    area math
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {frexp NUMBER}
    summary {Splits a double into a fraction and a power of 2, as a list.}
    description {
        Gives a list of two values: a fraction and an integer exponent, such that NUMBER is the fraction times 2 to the power of the exponent. The magnitude of the fraction is at least 0.5 and less than 1, and the fraction has the sign of NUMBER.

        Zero gives `0.0 0`, and `Inf` gives `Inf 0`. An integer too large for a double counts as `Inf`. NaN is an error. `ldexp` puts the two parts together again.

        The command is in Tcl 9.1 only.
    }
    returns {A list of a float and an integer: the fraction and the exponent.}
    see {{tcl::mathfunc ldexp} {tcl::mathfunc logb} modf fpclassify}
    argument NUMBER {
        type number
        summary {An integer of any size or a float.}
    }
    example {frexp 10} {0.625 4}
    example {frexp -3} {-0.75 2}
    example {frexp 1} {0.5 1}
    example {frexp 0.1} {0.8 -3}
    example {frexp 0} {0.0 0}
    example {frexp Inf} {Inf 0}
    example {lassign [frexp 10] f e; expr {ldexp($f, $e)}} 10.0 -note {ldexp puts the parts together again.}
    error {frexp NaN} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    error {frexp x} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    error {frexp} {wrong # args: should be "frexp floatValue"} {TCL WRONGARGS}
}
