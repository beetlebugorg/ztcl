# The command reference: tcl::mathfunc. The format is in
# docs/dev/reference-format.md.

command tcl::mathfunc {
    area math
    since 1.0.0-beta.1
    synopsis {tcl::mathfunc::NAME ?ARG ...?}
    synopsis {expr {NAME(?ARG, ...?)}}
    summary {The functions of `expr`, each one also a command of the namespace tcl::mathfunc.}
    description {
        Each function of `expr` is a command of the namespace `tcl::mathfunc`. `expr {sqrt(2)}` calls `tcl::mathfunc::sqrt 2`, and a script can call the command itself. The arguments of a call in `expr` are expressions, and they go to the command as values.

        An argument that is a number can be an integer of any size, a float, or a text that reads as a number, such as `0x10` or ` 7 ` with white space around it. `Inf` and `-Inf` are floats. `NaN` is an error for most functions. A function that gives a float gives `Inf` for a result too large for a double, and a domain error for an argument outside its range, such as `sqrt(-1)`.

        A proc in `tcl::mathfunc` adds a function to `expr`, and a proc of the same name replaces a function. `expr` looks for a function first in the namespace `tcl::mathfunc` inside the current namespace, then in `::tcl::mathfunc`, so a namespace can have functions of its own. A name with no command is the error `invalid command name`.

        The functions of the table below that have the tag Tcl 9.1 are in Tcl 9.1 only: the functions of C99 and the tests of the class of a float. Each one gives a float, except the tests, which give 0 or 1.
    }
    returns {The result of the function.}
    see {expr tcl::mathop incr fpclassify frexp modf remquo divmod}
    names {tcl::mathfunc::abs tcl::mathfunc::acos tcl::mathfunc::asin tcl::mathfunc::atan tcl::mathfunc::atan2 tcl::mathfunc::bool tcl::mathfunc::ceil tcl::mathfunc::cos tcl::mathfunc::cosh tcl::mathfunc::double tcl::mathfunc::entier tcl::mathfunc::exp tcl::mathfunc::floor tcl::mathfunc::fmod tcl::mathfunc::hypot tcl::mathfunc::int tcl::mathfunc::isqrt tcl::mathfunc::log tcl::mathfunc::log10 tcl::mathfunc::max tcl::mathfunc::min tcl::mathfunc::pow tcl::mathfunc::rand tcl::mathfunc::round tcl::mathfunc::sin tcl::mathfunc::sinh tcl::mathfunc::sqrt tcl::mathfunc::srand tcl::mathfunc::tan tcl::mathfunc::tanh tcl::mathfunc::wide}
    names {tcl::mathfunc::trunc tcl::mathfunc::acosh tcl::mathfunc::asinh tcl::mathfunc::atanh tcl::mathfunc::cbrt tcl::mathfunc::copysign tcl::mathfunc::dim tcl::mathfunc::erf tcl::mathfunc::erfc tcl::mathfunc::exp2 tcl::mathfunc::expm1 tcl::mathfunc::fma tcl::mathfunc::gamma tcl::mathfunc::isfinite tcl::mathfunc::isinf tcl::mathfunc::isnan tcl::mathfunc::isnormal tcl::mathfunc::issubnormal tcl::mathfunc::isunordered tcl::mathfunc::ldexp tcl::mathfunc::lgamma tcl::mathfunc::log1p tcl::mathfunc::log2 tcl::mathfunc::logb tcl::mathfunc::nextafter tcl::mathfunc::remainder tcl::mathfunc::signbit}
    release {Tcl 9.1 adds the functions of C99 and the tests of the class of a float, such as `trunc`, `log2`, `cbrt`, and `isnan`.}
    release {In Tcl 8.6 `int` keeps the low 64 bits of the integer part, as `wide` does. In Tcl 9.1 `int` gives the whole integer part, as `entier` does.}
    release {In Tcl 9.1 the message of an argument that is not a number names the value: `cannot use non-numeric string "x" as operand of "abs"`. In Tcl 8.6 it is `can't use non-numeric string as operand of "abs"`.}
    difference {`rand()` has a fixed seed in a new interpreter, so a script with no capability gives the same output in each run. Tcl seeds it from the clock.}
    difference {The functions of Tcl 9.1 come from `std.math` of Zig. The last digit of a result can differ from tclsh 9.1.0.}
    example {expr {max(3, 9, 4)}} 9
    example {expr {round(2.5)}} 3
    example {expr {isqrt(17)}} 4
    example {tcl::mathfunc::sqrt 16} 4.0 -note {The command of a function is a command like any other.}
    example {proc tcl::mathfunc::twice {x} {expr {$x * 2}}; expr {twice(21)}} 42 -note {A proc in tcl::mathfunc adds a function to expr.}
    example {namespace eval ::shapes { namespace eval tcl::mathfunc {}; proc tcl::mathfunc::cube {x} {expr {$x ** 3}}; expr {cube(2)} }} 8 -note {A function of the namespace ::shapes::tcl::mathfunc.}
    example {expr {trunc(-2.5)}} -2.0 -tcl 9.1
    example {expr {int(1e20)}} 100000000000000000000 -tcl 9.1
    example {expr {int(1e20)}} 7766279631452241920 -tcl 8.6
    error {expr {nope(1)}} {invalid command name "tcl::mathfunc::nope"} {TCL LOOKUP COMMAND tcl::mathfunc::nope}
    error {expr {trunc(1.5)}} {invalid command name "tcl::mathfunc::trunc"} {TCL LOOKUP COMMAND tcl::mathfunc::trunc} -tcl 8.6 -note {Tcl 8.6 has no trunc.}

    subcommand abs {
        synopsis {tcl::mathfunc::abs NUMBER}
        synopsis {expr {abs(NUMBER)}}
        summary {Gives the absolute value of a number.}
        description {Gives NUMBER with no sign. An integer gives an integer of any size, so `abs` of the smallest 64-bit integer is exact. A float gives a float, and `abs(-0.0)` is `0.0`.}
        returns {An integer or a float, 0 or more.}
        see {{tcl::mathfunc copysign} {tcl::mathfunc signbit}}
        argument NUMBER {
            type number
            summary {An integer or a float.}
        }
        example {expr {abs(-3)}} 3
        example {expr {abs(-3.5)}} 3.5
        example {expr {abs(-9223372036854775808)}} 9223372036854775808
        example {expr {abs(-0.0)}} 0.0
        error {expr {abs("x")}} {cannot use non-numeric string "x" as operand of "abs"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {abs("x")}} {can't use non-numeric string as operand of "abs"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {abs(1, 2)}} {too many arguments for math function "abs"} {TCL WRONGARGS}
        error {tcl::mathfunc::abs} {not enough arguments for math function "abs"} {TCL WRONGARGS}
    }

    subcommand acos {
        synopsis {tcl::mathfunc::acos NUMBER}
        synopsis {expr {acos(NUMBER)}}
        summary {Gives the arc cosine of a number, in radians.}
        description {Gives the angle from 0 to pi whose cosine is NUMBER. NUMBER must be from -1 to 1.}
        returns {A float from 0 to pi.}
        see {{tcl::mathfunc cos} {tcl::mathfunc asin} {tcl::mathfunc acosh}}
        argument NUMBER {
            type number
            summary {A number from -1 to 1.}
        }
        example {expr {acos(1)}} 0.0
        example {expr {acos(-1)}} 3.141592653589793
        example {expr {acos(0.5)}} 1.0471975511965979
        error {expr {acos(2)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {acos("x")}} {cannot use non-numeric string "x" as operand of "acos"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {acos("x")}} {can't use non-numeric string as operand of "acos"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand asin {
        synopsis {tcl::mathfunc::asin NUMBER}
        synopsis {expr {asin(NUMBER)}}
        summary {Gives the arc sine of a number, in radians.}
        description {Gives the angle from -pi/2 to pi/2 whose sine is NUMBER. NUMBER must be from -1 to 1.}
        returns {A float from -pi/2 to pi/2.}
        see {{tcl::mathfunc sin} {tcl::mathfunc acos} {tcl::mathfunc asinh}}
        argument NUMBER {
            type number
            summary {A number from -1 to 1.}
        }
        example {expr {asin(1)}} 1.5707963267948966
        example {expr {asin(0.5)}} 0.5235987755982989
        error {expr {asin(2)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {asin("x")}} {cannot use non-numeric string "x" as operand of "asin"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {asin("x")}} {can't use non-numeric string as operand of "asin"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand atan {
        synopsis {tcl::mathfunc::atan NUMBER}
        synopsis {expr {atan(NUMBER)}}
        summary {Gives the arc tangent of a number, in radians.}
        description {Gives the angle from -pi/2 to pi/2 whose tangent is NUMBER. Each number is valid: `atan(-Inf)` is -pi/2. For the angle of a point, use `atan2`.}
        returns {A float from -pi/2 to pi/2.}
        see {{tcl::mathfunc atan2} {tcl::mathfunc tan} {tcl::mathfunc atanh}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {atan(1)}} 0.7853981633974483
        example {expr {atan(-Inf)}} -1.5707963267948966
        error {expr {atan("x")}} {cannot use non-numeric string "x" as operand of "atan"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {atan("x")}} {can't use non-numeric string as operand of "atan"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {atan()}} {not enough arguments for math function "atan"} {TCL WRONGARGS}
    }

    subcommand atan2 {
        synopsis {tcl::mathfunc::atan2 Y X}
        synopsis {expr {atan2(Y, X)}}
        summary {Gives the angle of the point at X and Y, in radians.}
        description {Gives the angle from the positive x axis to the point (X, Y), from -pi to pi. The signs of both arguments choose the quadrant, so `atan2(0, -1)` is pi. `atan2(0, 0)` is 0.0. Y comes first.}
        returns {A float from -pi to pi.}
        see {{tcl::mathfunc atan} {tcl::mathfunc hypot}}
        argument Y {
            type number
            summary {The y coordinate.}
        }
        argument X {
            type number
            summary {The x coordinate.}
        }
        example {expr {atan2(1, 1)}} 0.7853981633974483
        example {expr {atan2(0, -1)}} 3.141592653589793
        example {expr {atan2(-1, 0)}} -1.5707963267948966
        example {expr {atan2(0, 0)}} 0.0
        error {expr {atan2(1)}} {not enough arguments for math function "atan2"} {TCL WRONGARGS}
        error {expr {atan2(1, "x")}} {cannot use non-numeric string "x" as operand of "atan2"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {atan2(1, "x")}} {can't use non-numeric string as operand of "atan2"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand bool {
        synopsis {tcl::mathfunc::bool VALUE}
        synopsis {expr {bool(VALUE)}}
        summary {Gives 1 or 0 for a boolean value or a number.}
        description {Gives 1 for a true value and 0 for a false value. A number is false when it is zero, so `bool(0.5)` is 1 and `bool(0.0)` is 0. A text is a boolean of Tcl: `yes`, `true`, and `on` are 1, and `no`, `false`, and `off` are 0.}
        returns {1 or 0.}
        see {{string is} if}
        argument VALUE {
            type {boolean or number}
            summary {A number or a boolean word.}
        }
        example {expr {bool("yes")}} 1
        example {expr {bool("off")}} 0
        example {expr {bool(2)}} 1
        example {expr {bool(0.0)}} 0
        error {expr {bool("x")}} {expected boolean value but got "x"} {TCL VALUE NUMBER}
        error {expr {bool()}} {not enough arguments for math function "bool"} {TCL WRONGARGS}
    }

    subcommand ceil {
        synopsis {tcl::mathfunc::ceil NUMBER}
        synopsis {expr {ceil(NUMBER)}}
        summary {Gives the smallest whole number at or above a number, as a float.}
        description {Rounds NUMBER up to a whole number and gives it as a float, also for an integer argument. A large integer loses the digits that a double does not keep. For an integer result, use `entier` on the result.}
        returns {A float with no fraction part.}
        see {{tcl::mathfunc floor} {tcl::mathfunc round} {tcl::mathfunc entier}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {ceil(1.2)}} 2.0
        example {expr {ceil(-1.2)}} -1.0
        example {expr {ceil(3)}} 3.0
        error {expr {ceil("x")}} {cannot use non-numeric string "x" as operand of "ceil"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {ceil("x")}} {can't use non-numeric string as operand of "ceil"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {ceil()}} {not enough arguments for math function "ceil"} {TCL WRONGARGS}
    }

    subcommand cos {
        synopsis {tcl::mathfunc::cos RADIANS}
        synopsis {expr {cos(RADIANS)}}
        summary {Gives the cosine of an angle in radians.}
        description {Gives the cosine of RADIANS. An infinite angle is a domain error.}
        returns {A float from -1 to 1.}
        see {{tcl::mathfunc sin} {tcl::mathfunc acos} {tcl::mathfunc cosh}}
        argument RADIANS {
            type number
            summary {The angle, in radians.}
        }
        example {expr {cos(0)}} 1.0
        example {expr {cos(3.141592653589793)}} -1.0
        example {expr {cos(1)}} 0.5403023058681398
        error {expr {cos(Inf)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {cos("x")}} {cannot use non-numeric string "x" as operand of "cos"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {cos("x")}} {can't use non-numeric string as operand of "cos"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand cosh {
        synopsis {tcl::mathfunc::cosh NUMBER}
        synopsis {expr {cosh(NUMBER)}}
        summary {Gives the hyperbolic cosine of a number.}
        description {Gives the hyperbolic cosine of NUMBER. A result too large for a double is `Inf`.}
        returns {A float, 1 or more.}
        see {{tcl::mathfunc sinh} {tcl::mathfunc tanh} {tcl::mathfunc acosh}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {cosh(0)}} 1.0
        example {expr {cosh(1)}} 1.5430806348152437
        example {expr {cosh(-1000)}} Inf
        error {expr {cosh("x")}} {cannot use non-numeric string "x" as operand of "cosh"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {cosh("x")}} {can't use non-numeric string as operand of "cosh"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {cosh()}} {not enough arguments for math function "cosh"} {TCL WRONGARGS}
    }

    subcommand double {
        synopsis {tcl::mathfunc::double NUMBER}
        synopsis {expr {double(NUMBER)}}
        summary {Gives a number as a float.}
        description {Gives NUMBER as a double. An integer gets the nearest double, and an integer too large for a double is an error. Use it to make `/` divide as floats: `double(1) / 3`.}
        returns {A float.}
        see {{tcl::mathfunc int} {tcl::mathfunc entier}}
        argument NUMBER {
            type number
            summary {An integer or a float.}
        }
        example {expr {double(3)}} 3.0
        example {expr {double(1) / 3}} 0.3333333333333333
        example {expr {double("0x10")}} 16.0
        error {expr {double(2**1024)}} {floating-point value too large to represent} NONE
        error {expr {double("x")}} {cannot use non-numeric string "x" as operand of "double"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {double("x")}} {can't use non-numeric string as operand of "double"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand entier {
        synopsis {tcl::mathfunc::entier NUMBER}
        synopsis {expr {entier(NUMBER)}}
        summary {Gives the integer part of a number, as an integer of any size.}
        description {Cuts the fraction part off NUMBER, toward zero, and gives an integer of any size. An integer stays as it is. `Inf` is an error.}
        returns {An integer.}
        see {{tcl::mathfunc int} {tcl::mathfunc wide} {tcl::mathfunc round}}
        argument NUMBER {
            type number
            summary {An integer or a finite float.}
        }
        example {expr {entier(3.9)}} 3
        example {expr {entier(-3.9)}} -3
        example {expr {entier(1e20)}} 100000000000000000000
        error {expr {entier(Inf)}} {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}
        error {expr {entier("x")}} {cannot use non-numeric string "x" as operand of "entier"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {entier("x")}} {can't use non-numeric string as operand of "entier"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand exp {
        synopsis {tcl::mathfunc::exp NUMBER}
        synopsis {expr {exp(NUMBER)}}
        summary {Gives e to the power of a number.}
        description {Gives e raised to NUMBER. A result too large for a double is `Inf`, and a result too small is `0.0`.}
        returns {A float, 0 or more.}
        see {{tcl::mathfunc log} {tcl::mathfunc expm1} {tcl::mathfunc exp2} {tcl::mathfunc pow}}
        argument NUMBER {
            type number
            summary {The exponent.}
        }
        example {expr {exp(0)}} 1.0
        example {expr {exp(1)}} 2.718281828459045
        example {expr {exp(1000)}} Inf
        example {expr {exp(-1000)}} 0.0
        error {expr {exp("x")}} {cannot use non-numeric string "x" as operand of "exp"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {exp("x")}} {can't use non-numeric string as operand of "exp"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {exp()}} {not enough arguments for math function "exp"} {TCL WRONGARGS}
    }

    subcommand floor {
        synopsis {tcl::mathfunc::floor NUMBER}
        synopsis {expr {floor(NUMBER)}}
        summary {Gives the largest whole number at or below a number, as a float.}
        description {Rounds NUMBER down to a whole number and gives it as a float, also for an integer argument.}
        returns {A float with no fraction part.}
        see {{tcl::mathfunc ceil} {tcl::mathfunc round} {tcl::mathfunc entier}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {floor(1.8)}} 1.0
        example {expr {floor(-1.2)}} -2.0
        example {expr {floor(7)}} 7.0
        error {expr {floor("x")}} {cannot use non-numeric string "x" as operand of "floor"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {floor("x")}} {can't use non-numeric string as operand of "floor"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {floor()}} {not enough arguments for math function "floor"} {TCL WRONGARGS}
    }

    subcommand fmod {
        synopsis {tcl::mathfunc::fmod X Y}
        synopsis {expr {fmod(X, Y)}}
        summary {Gives the remainder of a division of floats, with the sign of the dividend.}
        description {Gives X minus Y times the quotient X/Y cut toward zero. The result has the sign of X, so `fmod(-7, 3)` is `-1.0`, and `-7 % 3` is 2. A zero Y or an infinite X is a domain error. An infinite Y gives X.}
        returns {A float.}
        see {{tcl::mathfunc remainder} {tcl::mathop arithmetic} remquo divmod}
        argument X {
            type number
            summary {The dividend.}
        }
        argument Y {
            type number
            summary {The nonzero divisor.}
        }
        example {expr {fmod(7, 3)}} 1.0
        example {expr {fmod(-7, 3)}} -1.0
        example {expr {fmod(7.5, 2)}} 1.5
        example {expr {fmod(5, Inf)}} 5.0
        error {expr {fmod(7, 0)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {fmod(7)}} {not enough arguments for math function "fmod"} {TCL WRONGARGS}
    }

    subcommand hypot {
        synopsis {tcl::mathfunc::hypot X Y}
        synopsis {expr {hypot(X, Y)}}
        summary {Gives the length of the hypotenuse of a right triangle.}
        description {Gives the square root of X squared plus Y squared: the distance of the point (X, Y) from the origin. It does not overflow for large arguments, so `hypot(1e300, 1e300)` is finite.}
        returns {A float, 0 or more.}
        see {{tcl::mathfunc sqrt} {tcl::mathfunc atan2}}
        argument X {
            type number
            summary {One side.}
        }
        argument Y {
            type number
            summary {The other side.}
        }
        example {expr {hypot(3, 4)}} 5.0
        example {expr {hypot(1e300, 1e300)}} 1.4142135623730952e+300
        error {expr {hypot(3)}} {not enough arguments for math function "hypot"} {TCL WRONGARGS}
        error {expr {hypot("x", 1)}} {cannot use non-numeric string "x" as operand of "hypot"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {hypot("x", 1)}} {can't use non-numeric string as operand of "hypot"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand int {
        synopsis {tcl::mathfunc::int NUMBER}
        synopsis {expr {int(NUMBER)}}
        summary {Gives the integer part of a number.}
        description {
            Cuts the fraction part off NUMBER, toward zero.

            In Tcl 9.1 the result is an integer of any size, as with `entier`. In Tcl 8.6 the result keeps the low 64 bits, as with `wide`, so a value of 2**63 or more wraps around.
        }
        returns {An integer.}
        see {{tcl::mathfunc entier} {tcl::mathfunc wide} {tcl::mathfunc round}}
        argument NUMBER {
            type number
            summary {An integer or a finite float.}
        }
        example {expr {int(3.9)}} 3
        example {expr {int(-3.9)}} -3
        example {expr {int(1e20)}} 100000000000000000000 -tcl 9.1
        example {expr {int(1e20)}} 7766279631452241920 -tcl 8.6
        error {expr {int(Inf)}} {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}
        error {expr {int("x")}} {cannot use non-numeric string "x" as operand of "int"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {int("x")}} {can't use non-numeric string as operand of "int"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        release {Tcl 9.1 gives an integer of any size, and Tcl 8.6 keeps the low 64 bits.}
    }

    subcommand isqrt {
        synopsis {tcl::mathfunc::isqrt NUMBER}
        synopsis {expr {isqrt(NUMBER)}}
        summary {Gives the integer square root of a number.}
        description {Gives the largest integer whose square is at or below NUMBER. It is exact for an integer of any size. A float argument gives the integer square root of its integer part.}
        returns {An integer, 0 or more.}
        see {{tcl::mathfunc sqrt}}
        argument NUMBER {
            type number
            summary {A number, 0 or more.}
        }
        example {expr {isqrt(17)}} 4
        example {expr {isqrt(99)}} 9
        example {expr {isqrt(10**40)}} 100000000000000000000
        example {expr {isqrt(16.9)}} 4
        error {expr {isqrt(-1)}} {square root of negative argument} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {isqrt("x")}} {cannot use non-numeric string "x" as operand of "isqrt"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {isqrt("x")}} {can't use non-numeric string as operand of "isqrt"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand log {
        synopsis {tcl::mathfunc::log NUMBER}
        synopsis {expr {log(NUMBER)}}
        summary {Gives the natural logarithm of a number.}
        description {Gives the logarithm of NUMBER to the base e. `log(0)` is `-Inf`, and a negative number is a domain error. An integer too large for a double gives `Inf`.}
        returns {A float.}
        see {{tcl::mathfunc exp} {tcl::mathfunc log10} {tcl::mathfunc log2} {tcl::mathfunc log1p}}
        argument NUMBER {
            type number
            summary {A number, 0 or more.}
        }
        example {expr {log(1)}} 0.0
        example {expr {log(10)}} 2.302585092994046
        example {expr {log(0)}} -Inf
        error {expr {log(-1)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {log("x")}} {cannot use non-numeric string "x" as operand of "log"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {log("x")}} {can't use non-numeric string as operand of "log"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand log10 {
        synopsis {tcl::mathfunc::log10 NUMBER}
        synopsis {expr {log10(NUMBER)}}
        summary {Gives the logarithm of a number to the base 10.}
        description {Gives the logarithm of NUMBER to the base 10. `log10(0)` is `-Inf`, and a negative number is a domain error.}
        returns {A float.}
        see {{tcl::mathfunc log} {tcl::mathfunc log2}}
        argument NUMBER {
            type number
            summary {A number, 0 or more.}
        }
        example {expr {log10(1000)}} 3.0
        example {expr {log10(0.001)}} -3.0
        error {expr {log10(-1)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {log10("x")}} {cannot use non-numeric string "x" as operand of "log10"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {log10("x")}} {can't use non-numeric string as operand of "log10"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand max {
        synopsis {tcl::mathfunc::max NUMBER ?NUMBER ...?}
        synopsis {expr {max(NUMBER, ?NUMBER, ...?)}}
        summary {Gives the largest of one or more numbers.}
        description {Compares the arguments as numbers and gives the largest one as it is: an integer stays an integer and a float stays a float. Of two equal arguments the first one is the result, so `max(1, 1.0)` is 1. NaN is an error.}
        returns {One of the arguments.}
        see {{tcl::mathfunc min} lsort}
        argument NUMBER {
            type number
            repeats
            summary {A number.}
        }
        example {expr {max(3, 9, 4)}} 9
        example {expr {max(1, 2.5)}} 2.5
        example {expr {max(1, 1.0)}} 1
        example {tcl::mathfunc::max {*}{4 8 2}} 8 -note {With {*}, the command form works on the elements of a list.}
        error {expr {max()}} {not enough arguments to math function "max"} NONE
        error {expr {max("a", 1)}} {cannot use non-numeric string "a" as operand of "max"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {max("a", 1)}} {can't use non-numeric string as operand of "max"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand min {
        synopsis {tcl::mathfunc::min NUMBER ?NUMBER ...?}
        synopsis {expr {min(NUMBER, ?NUMBER, ...?)}}
        summary {Gives the smallest of one or more numbers.}
        description {Compares the arguments as numbers and gives the smallest one as it is: an integer stays an integer and a float stays a float. Of two equal arguments the first one is the result, so `min(1.0, 1)` is `1.0`. NaN is an error.}
        returns {One of the arguments.}
        see {{tcl::mathfunc max} lsort}
        argument NUMBER {
            type number
            repeats
            summary {A number.}
        }
        example {expr {min(3, 9, 4)}} 3
        example {expr {min(1.0, 1)}} 1.0
        error {expr {min()}} {not enough arguments to math function "min"} NONE
        error {expr {min(NaN, 1)}} {cannot use non-numeric floating-point value "NaN" as operand of "min"} {ARITH DOMAIN {non-numeric floating-point value}} -tcl 9.1
        error {expr {min(NaN, 1)}} {floating point value is Not a Number} NONE -tcl 8.6
    }

    subcommand pow {
        synopsis {tcl::mathfunc::pow X Y}
        synopsis {expr {pow(X, Y)}}
        summary {Gives a number to the power of another, as a float.}
        description {Gives X raised to Y as a float, also for integer arguments. A negative X with a Y that has a fraction part is a domain error. A result too large for a double is `Inf`. For an exact integer power, use the operator `**`.}
        returns {A float.}
        see {{tcl::mathop arithmetic} {tcl::mathfunc exp} {tcl::mathfunc sqrt}}
        argument X {
            type number
            summary {The base.}
        }
        argument Y {
            type number
            summary {The exponent.}
        }
        example {expr {pow(2, 10)}} 1024.0
        example {expr {pow(9, 0.5)}} 3.0
        example {expr {pow(2, -1)}} 0.5
        example {expr {pow(2, 2000)}} Inf
        error {expr {pow(-8, 1.0/3)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {pow(2)}} {not enough arguments for math function "pow"} {TCL WRONGARGS}
    }

    subcommand rand {
        synopsis {tcl::mathfunc::rand}
        synopsis {expr {rand()}}
        summary {Gives a pseudo-random float from 0 to 1.}
        description {
            Gives the next value of the pseudo-random generator of the interpreter: a float greater than 0 and less than 1. `srand` sets the seed and gives the first value. The generator is the one of Tcl, the minimal standard generator of Park and Miller, so a seed gives the numbers of tclsh.

            A new interpreter has a fixed seed, so the values are the same in each run of a script. The first `rand()` of a new interpreter is the same as the result of `srand(1)`.
        }
        returns {A float greater than 0 and less than 1.}
        see {{tcl::mathfunc srand}}
        example {expr {rand()}} 7.826369259425611e-6 -note {The first value of a new interpreter.}
        example {expr {srand(42)}} 0.00032870750889587566
        example {expr {rand()}} 0.5245871020129822 -note {The next value after srand(42), as in tclsh.}
        error {expr {rand(1)}} {too many arguments for math function "rand"} {TCL WRONGARGS}
        difference {Tcl seeds the generator from the clock, so its values change from run to run.}
    }

    subcommand round {
        synopsis {tcl::mathfunc::round NUMBER}
        synopsis {expr {round(NUMBER)}}
        summary {Gives the nearest integer to a number.}
        description {Rounds NUMBER to the nearest integer, and a half rounds away from zero: `round(2.5)` is 3 and `round(-2.5)` is -3. The result is an integer of any size. An integer stays as it is. `Inf` and NaN are errors.}
        returns {An integer.}
        see {{tcl::mathfunc entier} {tcl::mathfunc floor} {tcl::mathfunc ceil} {tcl::mathfunc trunc}}
        argument NUMBER {
            type number
            summary {An integer or a finite float.}
        }
        example {expr {round(2.5)}} 3
        example {expr {round(-2.5)}} -3
        example {expr {round(1.4)}} 1
        example {expr {round(1e20)}} 100000000000000000000
        error {expr {round(Inf)}} {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}
        error {expr {round("x")}} {cannot use non-numeric string "x" as operand of "round"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {round("x")}} {can't use non-numeric string as operand of "round"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand sin {
        synopsis {tcl::mathfunc::sin RADIANS}
        synopsis {expr {sin(RADIANS)}}
        summary {Gives the sine of an angle in radians.}
        description {Gives the sine of RADIANS. An infinite angle is a domain error.}
        returns {A float from -1 to 1.}
        see {{tcl::mathfunc cos} {tcl::mathfunc asin} {tcl::mathfunc sinh}}
        argument RADIANS {
            type number
            summary {The angle, in radians.}
        }
        example {expr {sin(0)}} 0.0
        example {expr {sin(3.141592653589793 / 2)}} 1.0
        error {expr {sin(Inf)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {sin("x")}} {cannot use non-numeric string "x" as operand of "sin"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {sin("x")}} {can't use non-numeric string as operand of "sin"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand sinh {
        synopsis {tcl::mathfunc::sinh NUMBER}
        synopsis {expr {sinh(NUMBER)}}
        summary {Gives the hyperbolic sine of a number.}
        description {Gives the hyperbolic sine of NUMBER. A result too large for a double is `Inf` or `-Inf`.}
        returns {A float.}
        see {{tcl::mathfunc cosh} {tcl::mathfunc tanh} {tcl::mathfunc asinh}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {sinh(0)}} 0.0
        example {expr {sinh(1)}} 1.1752011936438014
        example {expr {sinh(1000)}} Inf
        error {expr {sinh("x")}} {cannot use non-numeric string "x" as operand of "sinh"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {sinh("x")}} {can't use non-numeric string as operand of "sinh"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {sinh()}} {not enough arguments for math function "sinh"} {TCL WRONGARGS}
    }

    subcommand sqrt {
        synopsis {tcl::mathfunc::sqrt NUMBER}
        synopsis {expr {sqrt(NUMBER)}}
        summary {Gives the square root of a number, as a float.}
        description {Gives the square root of NUMBER as a float. A negative number is a domain error. An integer too large for a double gives `Inf`. For an exact square root of an integer, use `isqrt`.}
        returns {A float, 0 or more.}
        see {{tcl::mathfunc isqrt} {tcl::mathfunc cbrt} {tcl::mathfunc hypot}}
        argument NUMBER {
            type number
            summary {A number, 0 or more.}
        }
        example {expr {sqrt(16)}} 4.0
        example {expr {sqrt(2)}} 1.4142135623730951
        example {expr {sqrt(10**400)}} Inf
        error {expr {sqrt(-1)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {sqrt(NaN)}} {cannot use non-numeric floating-point value "NaN" as operand of "sqrt"} {ARITH DOMAIN {non-numeric floating-point value}} -tcl 9.1
        error {expr {sqrt(NaN)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN} -tcl 8.6
    }

    subcommand srand {
        synopsis {tcl::mathfunc::srand SEED}
        synopsis {expr {srand(SEED)}}
        summary {Sets the seed of the pseudo-random generator and gives its first value.}
        description {Sets the seed of the generator of `rand` from SEED and gives the first value of the new sequence. The same seed gives the same sequence. The seed must be an integer: `srand(1.5)` is an error, as in Tcl. A seed of any size is valid, and the generator uses its low 31 bits, so `srand(2147483649)` is `srand(1)`. A seed of 0 or 2147483647 becomes 123459876, as in Tcl.}
        returns {A float greater than 0 and less than 1: the first value of the new sequence.}
        see {{tcl::mathfunc rand}}
        argument SEED {
            type integer
            summary {The seed: an integer of any size.}
        }
        example {expr {srand(1)}} 7.826369259425611e-6
        example {expr {srand(2)}} 1.5652738518851222e-5
        example {expr {srand(2147483649)}} 7.826369259425611e-6 -note {The low 31 bits are 1.}
        example {expr {srand(0)}} 0.24257829889775176 -note {The seed 0 becomes 123459876.}
        error {expr {srand(1.5)}} {expected integer but got "1.5"} {TCL VALUE INTEGER} -tcl 8.6
        error {expr {srand(1.5)}} {} NONE -tcl 9.1 -note {tclsh 9.1 gives this error with no message.}
        error {expr {srand("x")}} {expected integer but got "x"} {TCL VALUE NUMBER} -tcl 8.6
        error {expr {srand("x")}} {} NONE -tcl 9.1
        error {expr {srand()}} {not enough arguments for math function "srand"} {TCL WRONGARGS}
    }

    subcommand tan {
        synopsis {tcl::mathfunc::tan RADIANS}
        synopsis {expr {tan(RADIANS)}}
        summary {Gives the tangent of an angle in radians.}
        description {Gives the tangent of RADIANS. Near pi/2 the result is large but finite, since no double is exactly pi/2.}
        returns {A float.}
        see {{tcl::mathfunc atan} {tcl::mathfunc tanh}}
        argument RADIANS {
            type number
            summary {The angle, in radians.}
        }
        example {expr {tan(0)}} 0.0
        example {expr {tan(1)}} 1.5574077246549023
        example {expr {tan(1.5707963267948966)}} 16331239353195370.0
        error {expr {tan("x")}} {cannot use non-numeric string "x" as operand of "tan"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {tan("x")}} {can't use non-numeric string as operand of "tan"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {tan()}} {not enough arguments for math function "tan"} {TCL WRONGARGS}
    }

    subcommand tanh {
        synopsis {tcl::mathfunc::tanh NUMBER}
        synopsis {expr {tanh(NUMBER)}}
        summary {Gives the hyperbolic tangent of a number.}
        description {Gives the hyperbolic tangent of NUMBER, from -1 to 1. A large argument gives 1.0 or -1.0.}
        returns {A float from -1 to 1.}
        see {{tcl::mathfunc sinh} {tcl::mathfunc cosh} {tcl::mathfunc atanh}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {tanh(1)}} 0.7615941559557649
        example {expr {tanh(1000)}} 1.0
        error {expr {tanh("x")}} {cannot use non-numeric string "x" as operand of "tanh"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {tanh("x")}} {can't use non-numeric string as operand of "tanh"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {tanh()}} {not enough arguments for math function "tanh"} {TCL WRONGARGS}
    }

    subcommand wide {
        synopsis {tcl::mathfunc::wide NUMBER}
        synopsis {expr {wide(NUMBER)}}
        summary {Gives the integer part of a number, cut to 64 bits.}
        description {Cuts the fraction part off NUMBER, toward zero, and keeps the low 64 bits of the integer as a signed integer. A value outside the range of 64 bits wraps around: `wide(2**63)` is the smallest 64-bit integer.}
        returns {An integer from -2**63 to 2**63-1.}
        see {{tcl::mathfunc int} {tcl::mathfunc entier}}
        argument NUMBER {
            type number
            summary {An integer or a finite float.}
        }
        example {expr {wide(3.9)}} 3
        example {expr {wide(-3.9)}} -3
        example {expr {wide(2**63)}} -9223372036854775808
        example {expr {wide(2**64 + 5)}} 5
        error {expr {wide("x")}} {cannot use non-numeric string "x" as operand of "wide"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {expr {wide("x")}} {can't use non-numeric string as operand of "wide"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
        error {expr {wide()}} {not enough arguments for math function "wide"} {TCL WRONGARGS}
    }

    subcommand acosh {
        synopsis {tcl::mathfunc::acosh NUMBER}
        synopsis {expr {acosh(NUMBER)}}
        summary {Gives the inverse hyperbolic cosine of a number.}
        description {Gives the number, 0 or more, whose hyperbolic cosine is NUMBER. NUMBER must be 1 or more.}
        returns {A float, 0 or more.}
        tcl 9.1
        see {{tcl::mathfunc cosh} {tcl::mathfunc acos}}
        argument NUMBER {
            type number
            summary {A number, 1 or more.}
        }
        example {expr {acosh(1)}} 0.0
        example {expr {acosh(10)}} 2.993222846126381
        error {expr {acosh(0.5)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {acosh("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {acosh(NaN)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    }

    subcommand asinh {
        synopsis {tcl::mathfunc::asinh NUMBER}
        synopsis {expr {asinh(NUMBER)}}
        summary {Gives the inverse hyperbolic sine of a number.}
        description {Gives the number whose hyperbolic sine is NUMBER. Each number is valid.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc sinh} {tcl::mathfunc asin}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {asinh(1)}} 0.881373587019543
        example {expr {asinh(-1)}} -0.881373587019543
        example {expr {asinh(1e-310)}} 1e-310
        error {expr {asinh("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {asinh()}} {not enough arguments for math function "asinh"} {TCL WRONGARGS}
        difference {tclsh 9.1.0 gives the error "floating-point value too large to represent" for some results below 2**-1022, such as `asinh(1e-310)`. ztcl gives the result.}
    }

    subcommand atanh {
        synopsis {tcl::mathfunc::atanh NUMBER}
        synopsis {expr {atanh(NUMBER)}}
        summary {Gives the inverse hyperbolic tangent of a number.}
        description {Gives the number whose hyperbolic tangent is NUMBER. NUMBER must be from -1 to 1. `atanh(1)` is `Inf`, and `atanh(-1)` is `-Inf`.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc tanh} {tcl::mathfunc atan}}
        argument NUMBER {
            type number
            summary {A number from -1 to 1.}
        }
        example {expr {atanh(0.5)}} 0.5493061443340548
        example {expr {atanh(1)}} Inf
        example {expr {atanh(-1)}} -Inf
        error {expr {atanh(2)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {atanh("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    }

    subcommand cbrt {
        synopsis {tcl::mathfunc::cbrt NUMBER}
        synopsis {expr {cbrt(NUMBER)}}
        summary {Gives the cube root of a number.}
        description {Gives the real cube root of NUMBER. A negative number has a negative cube root.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc sqrt} {tcl::mathfunc pow}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {cbrt(27)}} 3.0
        example {expr {cbrt(-8)}} -2.0
        example {expr {cbrt(2)}} 1.2599210498948732
        error {expr {cbrt("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {cbrt(NaN)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
        difference {tclsh 9.1.0 gives 3.0000000000000004 for `cbrt(27)`, and ztcl gives 3.0.}
    }

    subcommand copysign {
        synopsis {tcl::mathfunc::copysign X Y}
        synopsis {expr {copysign(X, Y)}}
        summary {Gives the magnitude of one number with the sign of another.}
        description {Gives the absolute value of X with the sign of Y. The sign of a zero counts: `copysign(3, -0.0)` is `-3.0`.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc abs} {tcl::mathfunc signbit}}
        argument X {
            type number
            summary {The magnitude.}
        }
        argument Y {
            type number
            summary {The number with the sign of the result.}
        }
        example {expr {copysign(3, -0.0)}} -3.0
        example {expr {copysign(-2, 1)}} 2.0
        example {expr {copysign(0, -1)}} -0.0
        error {expr {copysign(1)}} {not enough arguments for math function "copysign"} {TCL WRONGARGS}
        error {expr {copysign(1, NaN)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    }

    subcommand dim {
        synopsis {tcl::mathfunc::dim X Y}
        synopsis {expr {dim(X, Y)}}
        summary {Gives the positive difference of two numbers.}
        description {Gives X minus Y when X is greater than Y, and 0.0 otherwise. It is `fdim` of C.}
        returns {A float, 0 or more.}
        tcl 9.1
        see {{tcl::mathfunc max} {tcl::mathop arithmetic}}
        argument X {
            type number
            summary {The first number.}
        }
        argument Y {
            type number
            summary {The number to subtract.}
        }
        example {expr {dim(5, 3)}} 2.0
        example {expr {dim(3, 5)}} 0.0
        error {expr {dim(5)}} {not enough arguments for math function "dim"} {TCL WRONGARGS}
        error {expr {dim(NaN, 1)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    }

    subcommand erf {
        synopsis {tcl::mathfunc::erf NUMBER}
        synopsis {expr {erf(NUMBER)}}
        summary {Gives the error function of a number.}
        description {Gives the error function of NUMBER, from -1 to 1. `erf(Inf)` is 1.0.}
        returns {A float from -1 to 1.}
        tcl 9.1
        see {{tcl::mathfunc erfc}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {erf(0)}} 0.0
        example {expr {erf(1)}} 0.8427007929497149
        example {expr {erf(-1)}} -0.8427007929497149
        error {expr {erf("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {erf()}} {not enough arguments for math function "erf"} {TCL WRONGARGS}
    }

    subcommand erfc {
        synopsis {tcl::mathfunc::erfc NUMBER}
        synopsis {expr {erfc(NUMBER)}}
        summary {Gives the complementary error function of a number.}
        description {Gives 1 minus `erf(NUMBER)`, from 0 to 2. For a large NUMBER it keeps the digits that `1 - erf(NUMBER)` loses.}
        returns {A float from 0 to 2.}
        tcl 9.1
        see {{tcl::mathfunc erf}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {erfc(0)}} 1.0
        example {expr {erfc(1)}} 0.15729920705028513
        example {expr {erfc(3)}} 2.2090496998585438e-5
        error {expr {erfc("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {erfc()}} {not enough arguments for math function "erfc"} {TCL WRONGARGS}
    }

    subcommand exp2 {
        synopsis {tcl::mathfunc::exp2 NUMBER}
        synopsis {expr {exp2(NUMBER)}}
        summary {Gives 2 to the power of a number.}
        description {Gives 2 raised to NUMBER, as a float.}
        returns {A float, 0 or more.}
        tcl 9.1
        see {{tcl::mathfunc log2} {tcl::mathfunc exp} {tcl::mathfunc ldexp}}
        argument NUMBER {
            type number
            summary {The exponent.}
        }
        example {expr {exp2(10)}} 1024.0
        example {expr {exp2(-1)}} 0.5
        example {expr {exp2(0.5)}} 1.4142135623730951
        error {expr {exp2("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {exp2(NaN)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    }

    subcommand expm1 {
        synopsis {tcl::mathfunc::expm1 NUMBER}
        synopsis {expr {expm1(NUMBER)}}
        summary {Gives e to the power of a number, minus 1.}
        description {Gives `exp(NUMBER) - 1`. For a NUMBER near zero it keeps the digits that the subtraction loses.}
        returns {A float greater than -1.}
        tcl 9.1
        see {{tcl::mathfunc exp} {tcl::mathfunc log1p}}
        argument NUMBER {
            type number
            summary {The exponent.}
        }
        example {expr {expm1(1e-10)}} 1.00000000005e-10
        example {expr {expm1(1)}} 1.718281828459045
        example {expr {expm1(0)}} 0.0
        error {expr {expm1("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {expm1()}} {not enough arguments for math function "expm1"} {TCL WRONGARGS}
    }

    subcommand fma {
        synopsis {tcl::mathfunc::fma X Y Z}
        synopsis {expr {fma(X, Y, Z)}}
        summary {Gives X times Y plus Z with one rounding.}
        description {Gives X times Y plus Z, rounded once at the end. A product and then a sum round twice, so `fma(0.1, 10, -1)` keeps the error of 0.1 that `0.1 * 10 - 1` loses.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathop arithmetic}}
        argument X {
            type number
            summary {The first factor.}
        }
        argument Y {
            type number
            summary {The second factor.}
        }
        argument Z {
            type number
            summary {The number to add.}
        }
        example {expr {fma(2, 3, 4)}} 10.0
        example {expr {fma(0.1, 10, -1)}} 5.551115123125783e-17
        example {expr {0.1 * 10 - 1}} 0.0
        error {expr {fma(2, 3)}} {not enough arguments for math function "fma"} {TCL WRONGARGS}
        error {expr {fma(1, 2, 3, 4)}} {too many arguments for math function "fma"} {TCL WRONGARGS}
    }

    subcommand gamma {
        synopsis {tcl::mathfunc::gamma NUMBER}
        synopsis {expr {gamma(NUMBER)}}
        summary {Gives the gamma function of a number.}
        description {Gives the gamma function of NUMBER, so `gamma(N)` is the factorial of N-1 for a whole N. `gamma(0)` is `Inf`, and a negative whole number is a domain error. It is `tgamma` of C.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc lgamma}}
        argument NUMBER {
            type number
            summary {Any number except a negative whole number.}
        }
        example {expr {gamma(5)}} 24.0
        example {expr {gamma(0.5)}} 1.7724538509055159
        example {expr {gamma(-1.5)}} 2.363271801207354
        example {expr {gamma(0)}} Inf
        error {expr {gamma(-1)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {gamma("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    }

    subcommand isfinite {
        synopsis {tcl::mathfunc::isfinite NUMBER}
        synopsis {expr {isfinite(NUMBER)}}
        summary {Gives 1 when a number is finite.}
        description {Gives 1 when NUMBER as a double is neither infinite nor NaN. An integer too large for a double counts as infinite.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc isinf} {tcl::mathfunc isnan} fpclassify}
        argument NUMBER {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {isfinite(1.5)}} 1
        example {expr {isfinite(Inf)}} 0
        example {expr {isfinite(2**2000)}} 0
        error {expr {isfinite("x")}} {expected number but got "x"} {TCL VALUE NUMBER}
        error {expr {isfinite()}} {not enough arguments for math function "isfinite"} {TCL WRONGARGS}
    }

    subcommand isinf {
        synopsis {tcl::mathfunc::isinf NUMBER}
        synopsis {expr {isinf(NUMBER)}}
        summary {Gives 1 when a number is infinite.}
        description {Gives 1 when NUMBER as a double is `Inf` or `-Inf`. An integer too large for a double counts as infinite.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc isfinite} fpclassify}
        argument NUMBER {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {isinf(-Inf)}} 1
        example {expr {isinf(1)}} 0
        example {expr {isinf(2**2000)}} 1
        error {expr {isinf("x")}} {expected number but got "x"} {TCL VALUE NUMBER}
        error {expr {isinf()}} {not enough arguments for math function "isinf"} {TCL WRONGARGS}
    }

    subcommand isnan {
        synopsis {tcl::mathfunc::isnan NUMBER}
        synopsis {expr {isnan(NUMBER)}}
        summary {Gives 1 when a number is NaN.}
        description {Gives 1 when NUMBER is NaN, the float that is not a number, and 0 for each other number.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc isunordered} fpclassify}
        argument NUMBER {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {isnan(NaN)}} 1
        example {expr {isnan(1)}} 0
        error {expr {isnan("x")}} {expected number but got "x"} {TCL VALUE NUMBER}
        error {expr {isnan()}} {not enough arguments for math function "isnan"} {TCL WRONGARGS}
    }

    subcommand isnormal {
        synopsis {tcl::mathfunc::isnormal NUMBER}
        synopsis {expr {isnormal(NUMBER)}}
        summary {Gives 1 when a number is a normal float.}
        description {Gives 1 when NUMBER as a double is finite and nonzero and is not subnormal. Zero, a subnormal number such as 1e-310, `Inf`, and NaN give 0.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc issubnormal} fpclassify}
        argument NUMBER {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {isnormal(1.0)}} 1
        example {expr {isnormal(0)}} 0
        example {expr {isnormal(1e-310)}} 0
        error {expr {isnormal("x")}} {expected number but got "x"} {TCL VALUE NUMBER}
        error {expr {isnormal()}} {not enough arguments for math function "isnormal"} {TCL WRONGARGS}
    }

    subcommand issubnormal {
        synopsis {tcl::mathfunc::issubnormal NUMBER}
        synopsis {expr {issubnormal(NUMBER)}}
        summary {Gives 1 when a number is a subnormal float.}
        description {Gives 1 when NUMBER as a double is not zero and smaller in magnitude than the smallest normal double, about 2.2e-308.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc isnormal} fpclassify}
        argument NUMBER {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {issubnormal(1e-310)}} 1
        example {expr {issubnormal(1.0)}} 0
        example {expr {issubnormal(0)}} 0
        error {expr {issubnormal("x")}} {expected number but got "x"} {TCL VALUE NUMBER}
        error {expr {issubnormal()}} {not enough arguments for math function "issubnormal"} {TCL WRONGARGS}
    }

    subcommand isunordered {
        synopsis {tcl::mathfunc::isunordered X Y}
        synopsis {expr {isunordered(X, Y)}}
        summary {Gives 1 when either of two numbers is NaN.}
        description {Gives 1 when X or Y is NaN, so that the two have no order, and 0 otherwise.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc isnan}}
        argument X {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        argument Y {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {isunordered(NaN, 1)}} 1
        example {expr {isunordered(1, NaN)}} 1
        example {expr {isunordered(1, 2)}} 0
        error {expr {isunordered(1)}} {not enough arguments for math function "isunordered"} {TCL WRONGARGS}
        error {expr {isunordered("x", 1)}} {expected number but got "x"} {TCL VALUE NUMBER}
    }

    subcommand ldexp {
        synopsis {tcl::mathfunc::ldexp X EXP}
        synopsis {expr {ldexp(X, EXP)}}
        summary {Gives a number times 2 to the power of an integer.}
        description {Gives X times 2 raised to EXP. EXP must be an integer. It is the inverse of `frexp`. A result too large for a double is `Inf`.}
        returns {A float.}
        tcl 9.1
        see {frexp {tcl::mathfunc exp2}}
        argument X {
            type number
            summary {The number.}
        }
        argument EXP {
            type integer
            summary {The power of 2.}
        }
        example {expr {ldexp(0.625, 4)}} 10.0
        example {expr {ldexp(3, -1)}} 1.5
        example {expr {ldexp(1, 2000)}} Inf
        error {expr {ldexp(1, 1.5)}} {expected integer but got "1.5"} {TCL VALUE INTEGER}
        error {expr {ldexp(1, 2**70)}} {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}
        error {expr {ldexp(1)}} {not enough arguments for math function "ldexp"} {TCL WRONGARGS}
    }

    subcommand lgamma {
        synopsis {tcl::mathfunc::lgamma NUMBER}
        synopsis {expr {lgamma(NUMBER)}}
        summary {Gives the natural logarithm of the absolute value of the gamma function.}
        description {Gives the logarithm of the absolute value of `gamma(NUMBER)`. It is finite for arguments where `gamma` gives `Inf`, such as 200. At zero and at a negative whole number it is `Inf`.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc gamma}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {lgamma(10)}} 12.801827480081469
        example {expr {lgamma(100)}} 359.1342053695754
        example {expr {lgamma(0)}} Inf
        example {expr {lgamma(-1)}} Inf
        error {expr {lgamma("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {lgamma()}} {not enough arguments for math function "lgamma"} {TCL WRONGARGS}
    }

    subcommand log1p {
        synopsis {tcl::mathfunc::log1p NUMBER}
        synopsis {expr {log1p(NUMBER)}}
        summary {Gives the natural logarithm of 1 plus a number.}
        description {Gives `log(1 + NUMBER)`. For a NUMBER near zero it keeps the digits that the sum loses. `log1p(-1)` is `-Inf`, and a number below -1 is a domain error.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc log} {tcl::mathfunc expm1}}
        argument NUMBER {
            type number
            summary {A number, -1 or more.}
        }
        example {expr {log1p(1e-10)}} 9.999999999500001e-11
        example {expr {log1p(1)}} 0.6931471805599453
        example {expr {log1p(-1)}} -Inf
        error {expr {log1p(-2)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {log1p("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    }

    subcommand log2 {
        synopsis {tcl::mathfunc::log2 NUMBER}
        synopsis {expr {log2(NUMBER)}}
        summary {Gives the logarithm of a number to the base 2.}
        description {Gives the logarithm of NUMBER to the base 2. `log2(0)` is `-Inf`, and a negative number is a domain error.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc log} {tcl::mathfunc exp2} {tcl::mathfunc logb}}
        argument NUMBER {
            type number
            summary {A number, 0 or more.}
        }
        example {expr {log2(8)}} 3.0
        example {expr {log2(1024)}} 10.0
        example {expr {log2(0)}} -Inf
        error {expr {log2(-1)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {log2("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
    }

    subcommand logb {
        synopsis {tcl::mathfunc::logb NUMBER}
        synopsis {expr {logb(NUMBER)}}
        summary {Gives the binary exponent of a number.}
        description {Gives the exponent of NUMBER in base 2 as a float: the whole part of `log2(abs(NUMBER))`. The sign of NUMBER does not count. `logb(0)` is `-Inf`, and `logb(Inf)` is `Inf`.}
        returns {A float with no fraction part, or an infinity.}
        tcl 9.1
        see {{tcl::mathfunc log2} frexp}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {logb(10)}} 3.0
        example {expr {logb(-8)}} 3.0
        example {expr {logb(1e-310)}} -1030.0
        example {expr {logb(0)}} -Inf
        error {expr {logb("x")}} {expected floating-point number but got "x"} {TCL VALUE NUMBER}
        error {expr {logb()}} {not enough arguments for math function "logb"} {TCL WRONGARGS}
    }

    subcommand nextafter {
        synopsis {tcl::mathfunc::nextafter X Y}
        synopsis {expr {nextafter(X, Y)}}
        summary {Gives the next double after one number in the direction of another.}
        description {Gives the double next to X on the side of Y. When X equals Y it gives Y. From 0 it gives the smallest subnormal double, 5e-324, or its negative.}
        returns {A float.}
        tcl 9.1
        see {{tcl::mathfunc issubnormal}}
        argument X {
            type number
            summary {The start.}
        }
        argument Y {
            type number
            summary {The direction.}
        }
        example {expr {nextafter(1.0, 2)}} 1.0000000000000002
        example {expr {nextafter(1, 0)}} 0.9999999999999999
        example {expr {nextafter(0, 1)}} 5e-324
        example {expr {nextafter(1, 1)}} 1.0
        error {expr {nextafter(NaN, 1)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
        error {expr {nextafter(1)}} {not enough arguments for math function "nextafter"} {TCL WRONGARGS}
    }

    subcommand remainder {
        synopsis {tcl::mathfunc::remainder X Y}
        synopsis {expr {remainder(X, Y)}}
        summary {Gives the remainder of a division with the quotient rounded to the nearest integer.}
        description {Gives X minus Y times the quotient X/Y rounded to the nearest integer, with a half rounded to the even integer. The result can be negative for positive arguments: `remainder(7, 2)` is `-1.0`, since 3.5 rounds to 4. A zero Y or an infinite X is a domain error.}
        returns {A float, at most half of Y in magnitude.}
        tcl 9.1
        see {{tcl::mathfunc fmod} remquo divmod}
        argument X {
            type number
            summary {The dividend.}
        }
        argument Y {
            type number
            summary {The nonzero divisor.}
        }
        example {expr {remainder(7, 2)}} -1.0
        example {expr {remainder(-7, 2)}} 1.0
        example {expr {remainder(7.5, 2)}} -0.5
        example {expr {remainder(7, Inf)}} 7.0
        error {expr {remainder(7, 0)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
        error {expr {remainder(Inf, 2)}} {domain error: argument not in valid range} {ARITH DOMAIN {domain error: argument not in valid range}}
    }

    subcommand signbit {
        synopsis {tcl::mathfunc::signbit NUMBER}
        synopsis {expr {signbit(NUMBER)}}
        summary {Gives 1 when the sign bit of a number is set.}
        description {Gives 1 for a negative number, also for `-0.0` and for a NaN with the sign bit, and 0 otherwise.}
        returns {1 or 0.}
        tcl 9.1
        see {{tcl::mathfunc copysign} {tcl::mathfunc abs}}
        argument NUMBER {
            type number
            summary {An integer of any size, a float, or NaN.}
        }
        example {expr {signbit(-0.0)}} 1
        example {expr {signbit(-3)}} 1
        example {expr {signbit(0)}} 0
        error {expr {signbit("x")}} {expected number but got "x"} {TCL VALUE NUMBER}
        error {expr {signbit()}} {not enough arguments for math function "signbit"} {TCL WRONGARGS}
    }

    subcommand trunc {
        synopsis {tcl::mathfunc::trunc NUMBER}
        synopsis {expr {trunc(NUMBER)}}
        summary {Gives the integer part of a number, as a float.}
        description {Cuts the fraction part off NUMBER, toward zero, and gives a float. `trunc(-0.5)` is `-0.0`, and `trunc(Inf)` is `Inf`. For an integer result, use `entier`.}
        returns {A float with no fraction part, or an infinity.}
        tcl 9.1
        see {{tcl::mathfunc entier} {tcl::mathfunc floor} {tcl::mathfunc round}}
        argument NUMBER {
            type number
            summary {Any number.}
        }
        example {expr {trunc(-2.5)}} -2.0
        example {expr {trunc(2.7)}} 2.0
        example {expr {trunc(-0.5)}} -0.0
        example {tcl::mathfunc::trunc 3.5} 3.0
        error {expr {trunc("a")}} {expected floating-point number but got "a"} {TCL VALUE NUMBER}
        error {expr {trunc(NaN)}} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    }
}
