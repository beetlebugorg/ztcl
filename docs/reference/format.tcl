# The command reference: format. The format is in
# docs/dev/reference-format.md.

command format {
    area strings
    since 1.0.0-beta.1
    synopsis {format FORMATSTRING ?ARG ...?}
    summary {Makes a string from a template and values, as `printf` of C does.}
    description {
        Copies FORMATSTRING to the result, and puts a value in place of each conversion specifier. A specifier starts with `%` and ends with a conversion letter, such as `%d` for an integer or `%s` for a string. Each specifier uses the next ARG, in order. `%%` gives one `%` and uses no ARG.

        Between the `%` and the letter, a specifier can have these parts, in this order:

        - `N$`, a position: the specifier uses ARG number N, from 1. A FORMATSTRING has positions in each specifier or in none.
        - flags: `-` puts the value at the left of its width, `0` fills the width with zeros, also with `-` for an integer or a string, `+` gives a sign also to a positive number, a space puts a space before a positive number, and `#` gives the form with a prefix, such as `0x` for `%#x`.
        - a width: the least count of characters of the field. The field is filled with spaces on the left, or on the right with `-`.
        - a precision after a `.`: the count of digits after the point for `%f` and `%e`, the count of significant digits for `%g`, the least count of digits for an integer, and the most characters for `%s`. A width or a precision of more than 268,435,456 is an error, and a wide field uses one compute unit for each 4,096 characters of padding.
        - a size for an integer: `h`, `l`, `ll`, and in Tcl 9.1 also `L`, `j`, `q`, `z`, `t`, `I`, `I32`, and `I64`. A specifier has one size at most.

        A width or a precision of `*` uses its value from the next ARG.

        The size sets the count of bits of an integer. `h` keeps the low 16 bits, and `l` keeps 64 bits. `ll` keeps each digit, so an integer of any size prints in full. With no size, Tcl 8.6 keeps 64 bits and Tcl 9.1 keeps 32 bits. In Tcl 9.1, `L` is `ll`, `j`, `q`, `z`, `t`, and `I64` are `l`, and `I` and `I32` are the same as no size. A value with more bits than its size keeps the low bits, and `%d` reads them as a signed number.

        An ARG for an integer conversion can be an integer in any form of Tcl, such as `0x1F`, `0b101`, or ` 5 ` with spaces. An ARG for a float conversion can be an integer or a float.
    }
    returns {The new string.}
    see {scan {string repeat} {string cat} subst}
    release {With no size, an integer of Tcl 8.6 keeps 64 bits and an integer of Tcl 9.1 keeps 32 bits.}
    release {Tcl 9.1 has the sizes `L`, `j`, `q`, `z`, `t`, `I`, `I32`, and `I64`, and the conversions `%a`, `%A`, and `%p`. In Tcl 8.6 they are a bad field specifier.}
    release {`%#o` gives `0o10` in Tcl 9.1 and `010` in Tcl 8.6. `%#X` gives `0xFF` in Tcl 9.1 and `0XFF` in Tcl 8.6.}
    release {Tcl 9.1 reads an integer with `_` between its digits, such as `1_000`. In Tcl 8.6 it is an error.}
    difference {`format %A -1.5` gives `-0x1.8p+0`. Tcl 9.1.0 replaces a wrong character and gives `-xX1.8p+0`, also with a sign or blanks before the number.}
    difference {The `l` size and a conversion with no size have the widths of Tcl on Linux: `l` is 64 bits on each platform. On Windows, tclsh 8.6 keeps 32 bits for `%ld` and for `%d`.}
    argument FORMATSTRING {
        type string
        summary {The template: text with conversion specifiers that start with `%`.}
        choice %d {A signed integer in decimal. `%i` is the same.}
        choice %u {An unsigned integer in decimal: a negative value prints as the unsigned number of its bits.}
        choice %x {An integer in hexadecimal, with small letters. `%X` has capital letters.}
        choice %o {An integer in octal.}
        choice %b {An integer in binary.}
        choice %c {The character with the code point of an integer.}
        choice %s {A string.}
        choice %f {A float with a fixed point: six digits after the point by default.}
        choice %e {A float with an exponent, such as `1.234568e+04`. `%E` has a capital `E`.}
        choice %g {A float as `%e` when its exponent is below -4 or at least the precision, else as `%f`, with no zeros at the end. `%G` is `%g` with a capital `E`.}
        choice %a {A float in hexadecimal with a binary exponent, such as `0x1.8p+0`, only in Tcl 9.1. `%A` has capital digits.}
        choice %p {An integer as `%#lx`, only in Tcl 9.1. The value 0 is `0x0`.}
        choice %% {A `%` character. It uses no ARG.}
    }
    argument ARG {
        type value
        optional
        repeats
        summary {A value for a conversion specifier, in order.}
    }
    example {format "%-5s|%05.1f" ab 3.14159} {ab   |003.1}
    example {format "%s has %d items" cart 3} {cart has 3 items}
    example {format "%x %X %#x" 255 255 255} {ff FF 0xff}
    example {format |%5d| 42} {|   42|}
    example {format |%-5d| 42} {|42   |}
    example {format "%+d %+d" 42 -42} {+42 -42}
    example {format |%05d| -42} {|-0042|}
    example {format |%.3d| 7} {|007|}
    example {format "%.2f %f" 1 1} {1.00 1.000000}
    example {format "%e %.2e" 12345.678 12345.678} {1.234568e+04 1.23e+04}
    example {format "%g %g" 0.0001 100000000} {0.0001 1e+08}
    example {format "%a %.1a" 0.1 0.1} {0x1.999999999999ap-4 0x1.ap-4} -tcl 9.1
    example {format %.3s abcdef} abc
    example {format %c 65} A
    example {format %b 5} 101
    example {format {%2$s-%1$s} a b} b-a -note {A position uses the argument of that number.}
    example {format |%*d| 5 42} {|   42|} -note {The width comes from the argument 5.}
    example {format %.*f 2 3.14159} 3.14
    example {format %hd 70000} 4464 -note {h keeps the low 16 bits.}
    example {format %lld [expr {2**70}]} 1180591620717411303424
    example {format %d 4294967296} 4294967296 -tcl 8.6
    example {format %d 4294967296} 0 -tcl 9.1 -note {With no size, Tcl 9.1 keeps the low 32 bits.}
    example {format %u -1} 18446744073709551615 -tcl 8.6
    example {format %u -1} 4294967295 -tcl 9.1
    example {format %jd 4294967296} 4294967296 -tcl 9.1
    example {format "%#o %#X" 8 255} {010 0XFF} -tcl 8.6
    example {format "%#o %#X" 8 255} {0o10 0xFF} -tcl 9.1
    example {format %d 0x1F} 31
    error {format %d abc} {expected integer but got "abc"} {TCL VALUE NUMBER}
    error {format %d 1.5} {expected integer but got "1.5"} {TCL VALUE NUMBER}
    error {format %f abc} {expected floating-point number but got "abc"} {TCL VALUE NUMBER}
    error {format %f NaN} {floating point value is Not a Number} {TCL VALUE DOUBLE NAN}
    error {format %s%s a} {not enough arguments for all format specifiers} {TCL FORMAT FIELDVARMISMATCH}
    error {format {%1$s-%s} a b} {cannot mix "%" and "%n$" conversion specifiers} {TCL FORMAT MIXEDSPECTYPES}
    error {format {%3$s} a b} {"%n$" argument index out of range} {TCL FORMAT INDEXRANGE}
    error {format %y 1} {bad field specifier "y"} {TCL FORMAT BADTYPE}
    error {format %l 1} {format string ended in middle of field specifier} {TCL FORMAT INCOMPLETE} -note {A size with no conversion letter after it.}
    error {format %jd 1} {bad field specifier "j"} {TCL FORMAT BADTYPE} -tcl 8.6
    error {format %d 1_000} {expected integer but got "1_000"} {TCL VALUE NUMBER} -tcl 8.6
    error {format} {wrong # args: should be "format formatString ?arg ...?"} {TCL WRONGARGS}
}
