# The command reference: scan. The format is in
# docs/dev/reference-format.md.

command scan {
    area strings
    since 1.0.0-beta.1
    synopsis {scan STRING FORMAT ?VARNAME ...?}
    summary {Reads values from a string with a template of conversion specifiers.}
    description {
        Reads STRING from the start, as the template FORMAT says, and gives the values that it read. FORMAT has the conversion specifiers of `format`, such as `%d` and `%s`, with text between them:

        - A white space character of FORMAT matches any count of white space in STRING, also none. White space is each character of the class `space` of `string is`.
        - Another character of FORMAT must be the next character of STRING. When it is not, the scan stops.
        - A conversion specifier skips the white space of STRING before it, except `%c` and `%[...]`, and then reads one value.

        A specifier is `%`, then an optional position `N$` or `*`, then an optional width, then an optional size, then the conversion letter. `*` reads the value and drops it. A width is the most characters to read for the value. A size is `l`, `ll`, and in Tcl 9.1 also `L`, `j`, `q`, `z`, and `t`. A FORMAT has positions in each specifier or in none.

        With no VARNAME, `scan` gives a list with one element for each conversion that keeps its value. A conversion that read no value gives an empty element. An empty STRING gives an empty list.

        With VARNAME arguments, `scan` puts each value in the next variable, and gives the count of values that it read. A variable of a conversion that read no value does not change. When STRING ends before the first conversion, the result is -1. Each VARNAME must have a conversion of its own.

        An integer of `%d` with no size has 64 bits in Tcl 8.6 and 32 bits in Tcl 9.1. A value that the bits do not hold becomes the largest or the smallest integer of that size, such as 2147483647. In Tcl 9.1, a value from 2147483648 to 4294967295 keeps its low 32 bits, so 4294967295 is -1. With `l` it has 64 bits, and with `ll` it has any count of digits.
    }
    returns {The list of the values, or with VARNAME arguments the count of values read, or -1 when STRING ends before the first conversion.}
    see {format regexp split {string is}}
    release {An integer with no size has 64 bits in Tcl 8.6 and 32 bits in Tcl 9.1.}
    release {Tcl 9.1 has the sizes `L`, `j`, `q`, `z`, and `t`. In Tcl 8.6, `j`, `q`, `z`, and `t` are bad conversion characters.}
    difference {An integer with no size has the widths of Tcl on Linux: 64 bits with `--tcl 8.6`. On Windows, tclsh 8.6 reads 32 bits for `%d`.}
    argument STRING {
        type string
        summary {The text to read.}
    }
    argument FORMAT {
        type string
        summary {The template: text and conversion specifiers that start with `%`.}
        choice %d {A signed integer in decimal.}
        choice %u {An integer in decimal, given as an unsigned number: -1 is 18446744073709551615.}
        choice %i {A signed integer in the form of its prefix: `0x` for hexadecimal, `0` for octal, else decimal.}
        choice %o {An integer in octal.}
        choice %x {An integer in hexadecimal, with or without `0x`. `%X` is the same.}
        choice %b {An integer in binary.}
        choice %c {One character, given as its code point. It does not skip white space.}
        choice %s {A run of characters up to the next white space.}
        choice %f {A float. `%e`, `%E`, `%g`, and `%G` are the same.}
        choice {%[CHARS]} {The longest run of the characters of the set CHARS, such as `%[a-z]`. With `^` first, `%[^CHARS]` reads up to a character of the set. A `]` right after `[` or `[^` is part of the set.}
        choice %n {The count of characters read so far. It reads no character.}
        choice %% {A `%` character of STRING.}
    }
    argument VARNAME {
        type {variable name}
        optional
        repeats
        summary {A variable for the value of the next conversion.}
    }
    example {scan "12 apples" "%d %s"} {12 apples}
    example {scan "x=7" "x=%d" n} 1
    example {scan "x=7" "x=%d" n; set n} 7
    example {scan "12:30" %d:%d} {12 30}
    example {scan "12 : 30" "%d:%d"} {12 {}} -note {The character after 12 is a space, and the template has a colon there, so the scan stops.}
    example {scan "3.5" %d%s} {3 .5}
    example {scan ff %x} 255
    example {scan 0x10 %i} 16
    example {scan A %c} 65
    example {scan "a,b" {%[^,],%s}} {a b}
    example {scan "hello world" {%[a-z]}} hello
    example {scan "12345" %3d} 123
    example {scan "12 34" "%*d %d"} 34 -note {The first value is read and dropped.}
    example {scan "12 34" {%2$d %1$d}} {34 12}
    example {scan "12abc" "%d%n"} {12 2}
    example {scan "" %d n} -1
    example {scan "abc" %d n} 0
    example {scan "" %d} {}
    example {scan 99999999999 %d} 99999999999 -tcl 8.6
    example {scan 99999999999 %d} 2147483647 -tcl 9.1 -note {With no size, Tcl 9.1 reads 32 bits and clamps the value.}
    example {scan 99999999999 %ld} 99999999999
    example {scan 99999999999999999999 %lld} 99999999999999999999
    error {scan "12 34" {%2$d %d}} {cannot mix "%" and "%n$" conversion specifiers} {TCL FORMAT MIXEDSPECTYPES}
    error {scan 7 %d a b} {variable is not assigned by any conversion specifiers} {TCL FORMAT UNASSIGNED}
    error {scan 7 {%1$d %1$d}} {variable is assigned by multiple "%n$" conversion specifiers} {TCL FORMAT POLYASSIGNED}
    error {scan abc %2c} {field width may not be specified in %c conversion} {TCL FORMAT BADWIDTH}
    error {scan 7 %y} {bad scan conversion character "y"} {TCL FORMAT BADTYPE}
    error {scan abc {%[a-}} {unmatched [ in format string} {TCL FORMAT BRACKET}
    error {scan 7 %zd} {bad scan conversion character "z"} {TCL FORMAT BADTYPE} -tcl 8.6
    error {scan 7} {wrong # args: should be "scan string format ?varName ...?"} {TCL WRONGARGS}
}
