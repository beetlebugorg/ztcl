# The command reference: divmod. The format is in
# docs/dev/reference-format.md.

command divmod {
    area math
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {divmod DIVIDEND DIVISOR}
    summary {Gives the quotient and the remainder of two integers, as a list.}
    description {
        Divides DIVIDEND by DIVISOR and gives a list of two integers: the quotient and the remainder. The quotient is rounded down, as with `/` of `expr`, so the remainder has the sign of DIVISOR, as with `%`. The two values satisfy DIVIDEND = quotient * DIVISOR + remainder.

        Both arguments must be integers, of any size. A float is an error, also one with no fraction part, such as `7.0`. A zero DIVISOR is the error `divide by zero`.

        The command is in Tcl 9.1 only.
    }
    returns {A list of two integers: the quotient and the remainder.}
    see {{tcl::mathop arithmetic} remquo {tcl::mathfunc fmod}}
    argument DIVIDEND {
        type integer
        summary {The integer to divide.}
    }
    argument DIVISOR {
        type integer
        summary {The nonzero integer to divide by.}
    }
    example {divmod 7 2} {3 1}
    example {divmod -7 2} {-4 1}
    example {divmod 7 -2} {-4 -1}
    example {divmod -7 -2} {3 -1}
    example {divmod [expr {2**70}] 3} {393530540239137101141 1}
    example {divmod -9223372036854775808 -1} {9223372036854775808 0}
    error {divmod 7 0} {divide by zero} {ARITH DIVZERO {divide by zero}}
    error {divmod 7.5 2} {dividend must be an integer} {TCL VALUE INTEGER}
    error {divmod 7 2.5} {divisor must be an integer} {TCL VALUE INTEGER}
    error {divmod x 2} {expected number but got "x"} {TCL VALUE NUMBER}
    error {divmod 7} {wrong # args: should be "divmod dividend divisor"} {TCL WRONGARGS}
    difference {tclsh 9.1.0 gives a wrong quotient for `divmod 9223372036854775807 -1` and ends with SIGFPE for `divmod -9223372036854775808 -1`. ztcl gives the exact result.}
}
