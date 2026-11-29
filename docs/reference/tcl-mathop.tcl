# The command reference: tcl::mathop. The format is in
# docs/dev/reference-format.md.

command tcl::mathop {
    area math
    since 1.0.0-beta.1
    synopsis {tcl::mathop::OP ?ARG ...?}
    summary {The operators of `expr` as commands of the namespace tcl::mathop.}
    description {
        Each operator of `expr` except `&&`, `||`, and `?:` is also a command of the namespace `tcl::mathop`, such as `tcl::mathop::+`. A command gives the same result as its operator in `expr`, with the same rules for integers of any size, floats, and strings. Many of them accept any count of arguments: `tcl::mathop::+ 1 2 3` is 6.

        With `namespace path tcl::mathop` a script can write the operators as plain commands, such as `+ 1 2`. With `{*}` an operator works on each element of a list: `tcl::mathop::* {*}$list` is the product of the elements.

        The commands are in six groups, each with a page:
        - `arithmetic`: `+`, `-`, `*`, `/`, `%`, and `**`;
        - `bitwise`: `<<`, `>>`, `&`, `|`, `^`, and `~`;
        - `logic`: `!`;
        - `compare`: `==`, `!=`, `<`, `<=`, `>`, and `>=`;
        - `string`: `eq`, `ne`, and in Tcl 9.1 `lt`, `gt`, `le`, and `ge`;
        - `list`: `in` and `ni`.

        An argument of an operator is a value, never an expression: `tcl::mathop::+ 2**3 1` is an error.
    }
    returns {The result of the operator.}
    see {expr tcl::mathfunc incr proc}
    names {tcl::mathop::! tcl::mathop::!= tcl::mathop::% tcl::mathop::& tcl::mathop::* tcl::mathop::** tcl::mathop::+ tcl::mathop::- tcl::mathop::/ tcl::mathop::< tcl::mathop::<< tcl::mathop::<= tcl::mathop::== tcl::mathop::> tcl::mathop::>= tcl::mathop::>> tcl::mathop::^ tcl::mathop::eq tcl::mathop::in tcl::mathop::ne tcl::mathop::ni tcl::mathop::| tcl::mathop::~}
    names {tcl::mathop::lt tcl::mathop::gt tcl::mathop::le tcl::mathop::ge}
    release {Tcl 9.1 adds the string order operators `lt`, `gt`, `le`, and `ge`.}
    release {In Tcl 9.1 the message of an argument that is not a number names the value and the side, such as `cannot use non-numeric string "x" as right operand of "-"`. In Tcl 8.6 it is `can't use non-numeric string as operand of "-"`.}
    example {tcl::mathop::+ 1 2 3} 6
    example {tcl::mathop::< 1 2 3} 1
    example {namespace path tcl::mathop; * 2 [+ 3 4]} 14 -note {With namespace path the operators read as plain commands.}
    example {tcl::mathop::* {*}{2 3 4}} 24 -note {The product of the elements of a list.}
    example {tcl::mathop::lt a b c} 1 -tcl 9.1
    error {tcl::mathop::+ 2**3 1} {cannot use non-numeric string "2**3" as right operand of "+"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1 -note {An argument is a value. The command does not read it as an expression.}
    error {tcl::mathop::+ 2**3 1} {can't use non-numeric string as operand of "+"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    error {tcl::mathop::&& 1 1} {invalid command name "tcl::mathop::&&"} {TCL LOOKUP COMMAND tcl::mathop::&&} -note {&& and || have no command.}

    subcommand arithmetic {
        synopsis {tcl::mathop::+ ?NUMBER ...?}
        synopsis {tcl::mathop::- NUMBER ?NUMBER ...?}
        synopsis {tcl::mathop::* ?NUMBER ...?}
        synopsis {tcl::mathop::/ NUMBER ?NUMBER ...?}
        synopsis {tcl::mathop::% INTEGER INTEGER}
        synopsis {tcl::mathop::** ?NUMBER ...?}
        summary {The commands of the operators of arithmetic: add, subtract, multiply, divide, remainder, and power.}
        description {
            Each command works on numbers: integers of any size and floats. Two integers give an integer, and a float on either side gives a float.

            - `+` gives the sum of its arguments, and 0 with none.
            - `-` with one argument gives its negative. With more, it subtracts each argument after the first from the first, from left to right.
            - `*` gives the product of its arguments, and 1 with none.
            - `/` with one argument gives 1.0 divided by it. With more, it divides the first by each other argument, from left to right. Two integers give the integer quotient rounded down, so `/ -7 2` is -4. An integer zero divisor is the error `divide by zero`, and a float zero divisor gives `Inf`.
            - `%` needs two integers and gives the remainder of the division rounded down, with the sign of the divisor: `% -7 3` is 2. A float is an error.
            - `**` gives a power, and it groups from the right: `** 2 3 2` is 2 to the power of 9. With no argument it gives 1, and with one it gives that argument. An integer base with a negative integer exponent gives an integer, so `** 2 -1` is 0.
        }
        returns {A number: an integer when each argument is an integer, else a float, except `/` with one argument, which gives a float.}
        see {{tcl::mathfunc pow} {tcl::mathfunc fmod} divmod incr}
        argument NUMBER {
            type number
            summary {An integer of any size or a float.}
        }
        argument INTEGER {
            type integer
            summary {An integer of any size.}
        }
        example {tcl::mathop::+ 1 2 3} 6
        example {tcl::mathop::+} 0
        example {tcl::mathop::+ 9223372036854775807 1} 9223372036854775808 -note {An integer has any size.}
        example {tcl::mathop::- 5} -5
        example {tcl::mathop::- 10 1 2} 7
        example {tcl::mathop::* 2 2.5} 5.0
        example {tcl::mathop::/ 7 2} 3
        example {tcl::mathop::/ -7 2} -4
        example {tcl::mathop::/ 7.0 2} 3.5
        example {tcl::mathop::/ 4} 0.25
        example {tcl::mathop::/ 1.0 0} Inf
        example {tcl::mathop::% -7 3} 2
        example {tcl::mathop::% 7 -3} -2
        example {tcl::mathop::** 2 3 2} 512
        example {tcl::mathop::** 2 100} 1267650600228229401496703205376
        example {tcl::mathop::** 2 -1} 0
        error {tcl::mathop::/ 1 0} {divide by zero} {ARITH DIVZERO {divide by zero}}
        error {tcl::mathop::% 7 0} {divide by zero} {ARITH DIVZERO {divide by zero}}
        error {tcl::mathop::** 0 -1} {exponentiation of zero by negative power} {ARITH DOMAIN {exponentiation of zero by negative power}}
        error {tcl::mathop::-} {wrong # args: should be "tcl::mathop::- value ?value ...?"} {TCL WRONGARGS}
        error {tcl::mathop::% 7} {wrong # args: should be "tcl::mathop::% integer integer"} {TCL WRONGARGS}
        error {tcl::mathop::% 7.5 2} {cannot use floating-point value "7.5" as left operand of "%"} {ARITH DOMAIN {floating-point value}} -tcl 9.1
        error {tcl::mathop::% 7.5 2} {can't use floating-point value as operand of "%"} {ARITH DOMAIN {floating-point value}} -tcl 8.6
        error {tcl::mathop::- 1 x} {cannot use non-numeric string "x" as right operand of "-"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {tcl::mathop::- 1 x} {can't use non-numeric string as operand of "-"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand bitwise {
        synopsis {tcl::mathop::<< INTEGER SHIFT}
        synopsis {tcl::mathop::>> INTEGER SHIFT}
        synopsis {tcl::mathop::& ?INTEGER ...?}
        synopsis {tcl::mathop::| ?INTEGER ...?}
        synopsis {tcl::mathop::^ ?INTEGER ...?}
        synopsis {tcl::mathop::~ INTEGER}
        summary {The commands of the operators of bits: shifts, and, or, exclusive or, and not.}
        description {
            Each command works on integers of any size, as numbers in two's complement with an endless row of sign bits. A float is an error.

            - `<<` shifts INTEGER left by SHIFT bits, and the result grows with no limit: `<< 1 64` is 2 to the power of 64.
            - `>>` shifts INTEGER right by SHIFT bits, with the sign bit: `>> -8 1` is -4.
            - `&` gives the bitwise and of its arguments, and -1 with none.
            - `|` gives the bitwise or of its arguments, and 0 with none.
            - `^` gives the bitwise exclusive or of its arguments, and 0 with none.
            - `~` gives the bitwise not of one integer: `-INTEGER - 1`.

            A negative SHIFT is an error.
        }
        returns {An integer.}
        see {{tcl::mathop arithmetic} binary}
        argument INTEGER {
            type integer
            summary {An integer of any size.}
        }
        argument SHIFT {
            type integer
            summary {The count of bits to shift, 0 or more.}
        }
        example {tcl::mathop::<< 1 3} 8
        example {tcl::mathop::<< 1 64} 18446744073709551616
        example {tcl::mathop::>> -8 1} -4
        example {tcl::mathop::>> 1 100} 0
        example {tcl::mathop::& 12 10} 8
        example {tcl::mathop::&} -1
        example {tcl::mathop::| 1 2 4} 7
        example {tcl::mathop::^ 5 3} 6
        example {tcl::mathop::~ 5} -6
        error {tcl::mathop::<< 1 -1} {negative shift argument} NONE
        error {tcl::mathop::<< 1} {wrong # args: should be "tcl::mathop::<< integer shift"} {TCL WRONGARGS}
        error {tcl::mathop::~ 1 2} {wrong # args: should be "tcl::mathop::~ integer"} {TCL WRONGARGS}
        error {tcl::mathop::~ 1.5} {cannot use floating-point value "1.5" as operand of "~"} {ARITH DOMAIN {floating-point value}} -tcl 9.1
        error {tcl::mathop::~ 1.5} {can't use floating-point value as operand of "~"} {ARITH DOMAIN {floating-point value}} -tcl 8.6
    }

    subcommand logic {
        synopsis {tcl::mathop::! BOOLEAN}
        summary {The command of the operator not of logic.}
        description {
            `!` gives 1 when BOOLEAN is false and 0 when it is true. A number is false when it is zero. A text is a boolean of Tcl, such as `yes`, `no`, `true`, `false`, `on`, and `off`.

            The operators `&&` and `||` have no command. The arguments of a command are substituted before the call, so a command cannot skip its second argument as `&&` does.
        }
        returns {1 or 0.}
        see {{tcl::mathfunc bool} if {string is}}
        argument BOOLEAN {
            type {boolean or number}
            summary {A number or a boolean word.}
        }
        example {tcl::mathop::! 0} 1
        example {tcl::mathop::! 0.0} 1
        example {tcl::mathop::! yes} 0
        example {tcl::mathop::! 1.5} 0
        error {tcl::mathop::!} {wrong # args: should be "tcl::mathop::! boolean"} {TCL WRONGARGS}
        error {tcl::mathop::! x} {cannot use non-numeric string "x" as operand of "!"} {ARITH DOMAIN {non-numeric string}} -tcl 9.1
        error {tcl::mathop::! x} {can't use non-numeric string as operand of "!"} {ARITH DOMAIN {non-numeric string}} -tcl 8.6
    }

    subcommand compare {
        synopsis {tcl::mathop::== ?VALUE ...?}
        synopsis {tcl::mathop::!= VALUE VALUE}
        synopsis {tcl::mathop::< ?VALUE ...?}
        synopsis {tcl::mathop::<= ?VALUE ...?}
        synopsis {tcl::mathop::> ?VALUE ...?}
        synopsis {tcl::mathop::>= ?VALUE ...?}
        summary {The commands of the operators that compare values as numbers, or as strings when they are not numbers.}
        description {
            Two values that are both numbers compare as numbers, so `== 0x10 16` is 1. Otherwise they compare as strings, in the order of the code points of their characters.

            `==`, `<`, `<=`, `>`, and `>=` accept any count of arguments and give 1 when each pair of neighbor arguments is in the relation: `< 1 2 3` is 1. With no argument or one argument they give 1. `!=` needs exactly two arguments.

            NaN is a number that equals no number, also itself: `== NaN NaN` is 0, and `< 1 NaN` is 0.
        }
        returns {1 or 0.}
        see {{tcl::mathop string} {string compare} lsort}
        argument VALUE {
            type {number or string}
            summary {A value to compare.}
        }
        example {tcl::mathop::== 1 1.0 1} 1
        example {tcl::mathop::== 0x10 16} 1
        example {tcl::mathop::!= 1 2} 1
        example {tcl::mathop::< 1 2 3} 1
        example {tcl::mathop::< 1 3 2} 0
        example {tcl::mathop::< 10 9} 0 -note {Two numbers compare as numbers.}
        example {tcl::mathop::< 10 abc} 1 -note {A value that is not a number makes a comparison of strings.}
        example {tcl::mathop::<= 1 2 2 3} 1
        example {tcl::mathop::>= 3 3 1} 1
        example {tcl::mathop::<} 1
        example {tcl::mathop::== NaN NaN} 0
        example {tcl::mathop::== 08 8} 1 -tcl 9.1 -note {In Tcl 9.1, 08 is the decimal number 8.}
        example {tcl::mathop::== 08 8} 0 -tcl 8.6 -note {In Tcl 8.6, 08 is not an octal number, so the two compare as strings.}
        error {tcl::mathop::!= 1} {wrong # args: should be "tcl::mathop::!= value value"} {TCL WRONGARGS}
        error {tcl::mathop::!= 1 2 3} {wrong # args: should be "tcl::mathop::!= value value"} {TCL WRONGARGS}
        release {In Tcl 8.6 an integer with a leading 0 is octal, and a value such as `08` is not a number. In Tcl 9.1 a leading 0 has no meaning, and `08` is 8.}
    }

    subcommand string {
        synopsis {tcl::mathop::eq ?STRING ...?}
        synopsis {tcl::mathop::ne STRING STRING}
        synopsis {tcl::mathop::lt ?STRING ...?}
        synopsis {tcl::mathop::gt ?STRING ...?}
        synopsis {tcl::mathop::le ?STRING ...?}
        synopsis {tcl::mathop::ge ?STRING ...?}
        summary {The commands of the operators that compare values as strings.}
        description {
            Each command compares its arguments as strings, also when they are numbers: `eq 1 1.0` is 0, and `lt 10 9` is 1. The order is the order of the code points of the characters, so an uppercase ASCII letter comes before a lowercase one.

            `eq`, `lt`, `gt`, `le`, and `ge` accept any count of arguments and give 1 when each pair of neighbor arguments is in the relation. With no argument or one argument they give 1. `ne` needs exactly two arguments.

            `lt`, `gt`, `le`, and `ge` are in Tcl 9.1 only. In `expr` they have the precedence of `<`.
        }
        returns {1 or 0.}
        see {{tcl::mathop compare} {string compare} {string equal}}
        argument STRING {
            type string
            summary {A value to compare as a string.}
        }
        example {tcl::mathop::eq a a a} 1
        example {tcl::mathop::eq 1 1.0} 0
        example {tcl::mathop::ne 1 1.0} 1
        example {tcl::mathop::lt 10 9} 1 -tcl 9.1
        example {tcl::mathop::lt B a} 1 -tcl 9.1
        example {tcl::mathop::le a a b} 1 -tcl 9.1
        example {tcl::mathop::ge 2 10} 1 -tcl 9.1
        example {expr {"b" gt "a"}} 1 -tcl 9.1
        error {tcl::mathop::ne a b c} {wrong # args: should be "tcl::mathop::ne value value"} {TCL WRONGARGS}
        error {tcl::mathop::lt a b} {invalid command name "tcl::mathop::lt"} {TCL LOOKUP COMMAND tcl::mathop::lt} -tcl 8.6 -note {Tcl 8.6 has no lt.}
        release {Tcl 9.1 adds `lt`, `gt`, `le`, and `ge`.}
    }

    subcommand list {
        synopsis {tcl::mathop::in VALUE LIST}
        synopsis {tcl::mathop::ni VALUE LIST}
        summary {The commands of the operators that test whether a list has an element.}
        description {
            `in` gives 1 when an element of LIST is the same string as VALUE, and `ni` gives 1 when no element is. The test compares strings, so `in 2.0 {1 2 3}` is 0. An empty LIST has no element.
        }
        returns {1 or 0.}
        see {lsearch {tcl::mathop string}}
        argument VALUE {
            type string
            summary {The value to look for.}
        }
        argument LIST {
            type list
            summary {The list to search.}
        }
        example {tcl::mathop::in b {a b c}} 1
        example {tcl::mathop::ni z {a b}} 1
        example {tcl::mathop::in 2.0 {1 2 3}} 0
        example {tcl::mathop::in {} {{}}} 1
        example {tcl::mathop::ni {} {}} 1
        error {tcl::mathop::in a} {wrong # args: should be "tcl::mathop::in value list"} {TCL WRONGARGS}
        error {tcl::mathop::ni a b c} {wrong # args: should be "tcl::mathop::ni value list"} {TCL WRONGARGS}
        error "tcl::mathop::in a \"\{\"" {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }
}
