# The command reference: remquo. The format is in
# docs/dev/reference-format.md.

command remquo {
    area math
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {remquo DIVIDEND DIVISOR}
    summary {Gives the remainder of `remainder()` and the low bits of the rounded quotient, as a list.}
    description {
        Gives a list of two values. The first is `remainder(DIVIDEND, DIVISOR)`: DIVIDEND minus DIVISOR times the quotient rounded to the nearest integer, with a half rounded to the even integer. The second is the low 3 bits of the magnitude of that rounded quotient, with the sign of the quotient, so it is from -7 to 7.

        The bits of the quotient are enough to reduce an angle to an octant, as code for sine and cosine does. A zero DIVISOR or an infinite DIVIDEND is a domain error, and NaN is an error. An infinite DIVISOR gives DIVIDEND and 0.

        The command is in Tcl 9.1 only.
    }
    returns {A list of a float and an integer: the remainder and the low bits of the quotient.}
    see {{tcl::mathfunc remainder} {tcl::mathfunc fmod} divmod}
    argument DIVIDEND {
        type number
        summary {The number to divide.}
    }
    argument DIVISOR {
        type number
        summary {The nonzero number to divide by.}
    }
    example {remquo 7 2} {-1.0 4} -note {7/2 is 3.5, which rounds to the even 4.}
    example {remquo 100 3} {1.0 1} -note {The quotient 33 is 100001 in binary, with the low 3 bits 001.}
    example {remquo -7 2} {1.0 -4}
    example {remquo 29 3} {-1.0 2}
    example {remquo 7 Inf} {7.0 0}
    error {remquo 7 0} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
    error {remquo Inf 2} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
    error {remquo NaN 2} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    error {remquo x 2} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    error {remquo 1 2 3} {wrong # args: should be "remquo dividend divisor"} {TCL WRONGARGS}
    difference {tclsh 9.1.0 gives NaN and an undefined quotient for a zero divisor or an infinite dividend. ztcl gives a domain error, as `remainder()` does.}
}
