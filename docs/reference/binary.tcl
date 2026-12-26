# The command reference: binary. The format is in
# docs/dev/reference-format.md.

command binary {
    area strings
    since 1.0.0-beta.1
    synopsis {binary SUBCOMMAND ?ARG ...?}
    summary {Packs values into bytes, reads values from bytes, and encodes bytes as text.}
    description {
        The commands for byte strings. A byte string is a string where each character is below U+0100 and stands for one byte. `binary format` and `binary encode` give a byte string, and `encoding convertto` and a channel with `-translation binary` give one too. A character at U+0100 or above in a byte string stands for the low 8 bits of its code.

        `binary format` and `binary scan` use a template of fields. A field is a letter, then an optional count: a number or `*`. White space between fields is ignored. The letter says the type and the size of the value, and for a number the byte order: little endian (the low byte first), big endian (the high byte first), or the order of the host.

        `binary encode` and `binary decode` change bytes to text and back in the forms `base64`, `hex`, and `uuencode`.

        A unique prefix of a subcommand is the subcommand: `binary f a2 x` is `binary format a2 x`.
    }
    returns {The result of the subcommand.}
    see {encoding {string length} format scan}
    release {In Tcl 9.1, `binary scan` has the field `C`: the bytes before the first zero byte.}
    example {binary encode hex [binary format S 4660]} 1234
    example {binary scan [binary format c3 {1 2 3}] c* l; set l} {1 2 3}
    example {binary encode base64 hello} aGVsbG8=
    example {binary decode hex 68656c6c6f} hello
    error {binary bogus} {unknown or ambiguous subcommand "bogus": must be decode, encode, format, or scan} {TCL LOOKUP SUBCOMMAND bogus}
    example {binary encode hex [binary f a2 x]} 7800 -note {A unique prefix of a subcommand is the subcommand.}
    error {binary} {wrong # args: should be "binary subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand format {
        synopsis {binary format FORMATSTRING ?ARG ...?}
        summary {Packs values into a byte string with a template of fields.}
        description {
            Makes a byte string from the ARG values, one field of FORMATSTRING after the other. Each field uses the next ARG, except `x`, `X`, and `@`, which use none.

            For the fields of text (`a`, `A`, `b`, `B`, `h`, and `H`), the count is the count of bytes, bits, or hexadecimal digits to use from the ARG, and `*` uses all of it. A value shorter than the count is filled: `a` with zero bytes, `A` with spaces, and the others with zero bits. With no count the field uses one unit. A character of the ARG of `a` or `A` at U+0100 or above gives the low 8 bits of its code.

            For the fields of numbers, the ARG of a field with no count is one number. With a count, the ARG is a list, and the field uses that count of its elements, or each element with `*`. A list with fewer elements than the count is an error, and the elements after the count are ignored. An integer keeps the low bits of its size, so 256 in a field of 8 bits gives a zero byte.

            The result is a byte string: use `binary encode hex` to see its bytes.
        }
        returns {A byte string.}
        see {{binary scan} {binary encode} {encoding convertto}}
        argument FORMATSTRING {
            type string
            summary {The template: fields, each a letter and an optional count.}
            choice a {Bytes of a string, filled with zero bytes.}
            choice A {Bytes of a string, filled with spaces.}
            choice b {Bits from a string of 0 and 1, the low bit of each byte first.}
            choice B {Bits from a string of 0 and 1, the high bit of each byte first.}
            choice h {Hexadecimal digits, the low half of each byte first.}
            choice H {Hexadecimal digits, the high half of each byte first.}
            choice c {An integer of 8 bits.}
            choice s {An integer of 16 bits, little endian. `S` is big endian, and `t` is the order of the host.}
            choice i {An integer of 32 bits, little endian. `I` is big endian, and `n` is the order of the host.}
            choice w {An integer of 64 bits, little endian. `W` is big endian, and `m` is the order of the host.}
            choice f {A float of 32 bits in the order of the host. `r` is little endian, and `R` is big endian.}
            choice d {A float of 64 bits in the order of the host. `q` is little endian, and `Q` is big endian.}
            choice x {A zero byte for each count. It uses no ARG.}
            choice X {Moves the cursor back by the count of bytes. It uses no ARG.}
            choice @ {Moves the cursor to the byte of the count, from 0, and fills with zero bytes up to it. It uses no ARG.}
        }
        argument ARG {
            type value
            optional
            repeats
            summary {A value for the next field that uses one: a string, a number, or a list of numbers.}
        }
        example {binary encode hex [binary format S 4660]} 1234
        example {binary encode hex [binary format s 4660]} 3412
        example {binary encode hex [binary format I 305419896]} 12345678
        example {binary encode hex [binary format i 305419896]} 78563412
        example {binary encode hex [binary format W 0x1122334455667788]} 1122334455667788
        example {binary encode hex [binary format c3 {17 34 51}]} 112233
        example {binary encode hex [binary format c* {17 34 51}]} 112233
        example {binary encode hex [binary format c2 {17 34 51}]} 1122 -note {The elements after the count are ignored.}
        example {binary encode hex [binary format a3 ab]} 616200
        example {binary encode hex [binary format A3 ab]} 616220
        example {binary encode hex [binary format H* abc]} abc0
        example {binary encode hex [binary format B8 10000001]} 81
        example {binary encode hex [binary format R 1.5]} 3fc00000
        example {binary encode hex [binary format Q 1.5]} 3ff8000000000000
        example {binary encode hex [binary format a1x2a1 a b]} 61000062
        example {binary encode hex [binary format a2@4 ab]} 61620000
        example {binary encode hex [binary format a2X1a1 ab c]} 6163
        example {binary encode hex [binary format "c c" 17 34]} 1122 -note {White space between fields is ignored.}
        example {binary encode hex [binary format c 272]} 10 -note {272 is 0x110, and c keeps the low 8 bits.}
        example {binary encode hex [binary format a* é]} e9
        error {binary format c} {not enough arguments for all format specifiers} NONE
        error {binary format c4 {1 2 3}} {number of elements in list does not match count} NONE
        error {binary format c abc} {expected integer but got "abc"} {TCL VALUE NUMBER}
        error {binary format f abc} {expected floating-point number but got "abc"} {TCL VALUE NUMBER}
        error {binary format H* xyz} {expected hexadecimal string but got "xyz" instead} NONE
        error {binary format B* 102} {expected binary string but got "102" instead} NONE
        error {binary format z 1} {bad field specifier "z"} NONE
        error {binary format} {wrong # args: should be "binary format formatString ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand scan {
        synopsis {binary scan STRING FORMATSTRING ?VARNAME ...?}
        summary {Reads values from a byte string into variables with a template of fields.}
        description {
            Reads the bytes of STRING, one field of FORMATSTRING after the other, and puts the value of each field in the next VARNAME. The fields `x`, `X`, and `@` move the cursor and use no variable. The result is the count of variables that got a value.

            The letters are the letters of `binary format`, and a count has the same meaning. A field of text gives a string: the bytes for `a`, the bytes with no trailing spaces and zero bytes for `A`, and a string of digits for `b`, `B`, `h`, and `H`. A field of numbers with no count gives one number, and with a count or `*` a list of numbers.

            An integer is signed. A `u` after the letter of an integer of 8, 16, or 32 bits, such as `cu` or `Iu`, reads it as unsigned.

            When STRING has fewer bytes than a field needs, the scan stops there: that variable and the ones after it do not change. A `*` uses each byte that is left, and for a field of numbers only as many whole values as the bytes hold.
        }
        returns {The count of variables that got a value.}
        see {{binary format} {encoding convertfrom} scan}
        release {Tcl 9.1 has the field `C`: the bytes up to the first zero byte of the field. In Tcl 8.6 it is a bad field specifier.}
        argument STRING {
            type {byte string}
            summary {The bytes to read.}
        }
        argument FORMATSTRING {
            type string
            summary {The template: fields, each a letter, an optional `u`, and an optional count.}
        }
        argument VARNAME {
            type {variable name}
            optional
            repeats
            summary {A variable for the value of the next field that reads one.}
        }
        example {binary scan [binary format c3 {1 2 3}] c* l} 1
        example {binary scan [binary format c3 {1 2 3}] c* l; set l} {1 2 3}
        example {binary scan \x01\x02 S v; set v} 258
        example {binary scan \x01\x02 s v; set v} 513
        example {binary scan \xff c v; set v} -1
        example {binary scan \xff cu v; set v} 255
        example {binary scan \xff\xff\xff\xff iu v; set v} 4294967295
        example {binary scan abc H* v; set v} 616263
        example {binary scan \x81 B* v; set v} 10000001
        example {binary scan "ab  " A* v; set v} ab
        example {binary scan abc a1X1a1 x y; list $x $y} {a a}
        example {binary scan abc @2a1 v; set v} c
        example {binary scan \x01\x02\x03 c2c v w; list $v $w} {{1 2} 3}
        example {binary scan \x01\x02\x03 s* v; set v} 513 -note {Three bytes hold one value of 16 bits.}
        example {set v old; list [binary scan ab a3 v] $v} {0 old} -note {The field needs three bytes, so v does not change.}
        example {binary scan [binary format d 1.5] d v; set v} 1.5
        example {binary scan "ab\0cd" C* v; set v} ab -tcl 9.1
        error {binary scan abc c} {not enough arguments for all format specifiers} NONE
        error {binary scan abc z v} {bad field specifier "z"} NONE
        error {binary scan "ab\0cd" C* v} {bad field specifier "C"} NONE -tcl 8.6
        error {binary scan abc} {wrong # args: should be "binary scan value formatString ?varName ...?"} {TCL WRONGARGS}
    }

    subcommand encode {
        flags {--allow channels}
        synopsis {binary encode base64 ?-maxlen LENGTH? ?-wrapchar CHAR? DATA}
        synopsis {binary encode hex DATA}
        synopsis {binary encode uuencode ?-maxlen LENGTH? ?-wrapchar CHAR? DATA}
        summary {Gives the bytes of a byte string as text: base64, hexadecimal, or uuencode.}
        description {
            Encodes the bytes of DATA as text in one of three forms, the word after `encode`:

            - `base64`: four characters of the 64 of base64 for each three bytes, with `=` at the end to fill the last group.
            - `hex`: two small hexadecimal digits for each byte.
            - `uuencode`: lines of the form of uuencode, each with a length character first. The result ends with a newline.

            `-maxlen` and `-wrapchar` set the lines of `base64` and `uuencode`. `hex` has no options. A character of DATA at U+0100 or above is an error in Tcl 9.1, and stands for the low 8 bits of its code in Tcl 8.6, so encode text with `encoding convertto` first.
        }
        returns {The text.}
        see {{binary decode} {encoding convertto}}
        argument DATA {
            type {byte string}
            summary {The bytes to encode.}
        }
        example {binary encode base64 hello} aGVsbG8=
        example {binary encode hex hello} 68656c6c6f
        example {binary encode uuencode hello} "%:&5L;&\\\n"
        example {binary encode base64 [encoding convertto utf-8 é]} w6k=
        example {binary encode base64 ""} {}
        error {binary encode bogus x} {unknown subcommand "bogus": must be base64, hex, or uuencode} {TCL LOOKUP SUBCOMMAND bogus}
        error {binary encode hex -maxlen 2 x} {wrong # args: should be "binary encode hex data"} {TCL WRONGARGS}
        error {binary encode base64} {wrong # args: should be "binary encode base64 ?-maxlen len? ?-wrapchar char? data"} {TCL WRONGARGS}
        error {binary encode} {wrong # args: should be "binary encode subcommand ?arg ...?"} {TCL WRONGARGS}
        option -maxlen {
            value LENGTH
            type {integer, 0 or more}
            default {0 for base64, 61 for uuencode}
            summary {Breaks the text into lines of at most LENGTH characters.}
            description {With a LENGTH above 0, `-wrapchar` goes after each LENGTH characters of `base64` text. A LENGTH of 0 gives one line. For `uuencode`, LENGTH counts each character of a line with its length character, and a LENGTH below 5 is an error.}
            example {binary encode uuencode -maxlen 9 xxxxxxxxxx} "&>'AX>'AX\n\$>'AX>`\n" -note {A line of 9 characters holds 6 bytes.}
            example {binary encode base64 -maxlen 4 hello} "aGVs\nbG8="
            example {binary encode base64 -maxlen 0 hello} aGVsbG8=
            error {binary encode base64 -maxlen x x} {expected integer but got "x"} {TCL VALUE NUMBER} -tcl 9.1
            error {binary encode base64 -maxlen x x} {expected integer but got "x"} {TCL VALUE INTEGER} -tcl 8.6
            error {binary encode base64 -maxlen -1 x} {line length out of range} {TCL BINARY ENCODE LINE_LENGTH}
            error {binary encode uuencode -maxlen 1 x} {line length out of range} {TCL BINARY ENCODE LINE_LENGTH}
        }
        option -wrapchar {
            value CHAR
            type string
            default {a newline}
            summary {Sets the text between two lines.}
            description {CHAR goes between the lines of `-maxlen`, and for `uuencode` at the end of each line. An empty CHAR joins the lines. For `uuencode`, only a tab, VT, FF, and CR can be in CHAR before its newline.}
            example {binary encode base64 -maxlen 4 -wrapchar | hello} aGVs|bG8=
            example {binary encode base64 -wrapchar "" -maxlen 4 hello} aGVsbG8=
            example {binary encode uuencode -wrapchar "" hello} "%:&5L;&\\"
            error {binary encode uuencode -wrapchar | hello} {invalid wrapchar; will defeat decoding} {TCL BINARY ENCODE WRAPCHAR}
            error {binary encode base64 -bogus 1 x} {bad option "-bogus": must be -maxlen or -wrapchar} {TCL LOOKUP INDEX option -bogus}
        }
    }

    subcommand decode {
        flags {--allow channels}
        synopsis {binary decode base64 ?-strict? DATA}
        synopsis {binary decode hex ?-strict? DATA}
        synopsis {binary decode uuencode ?-strict? DATA}
        summary {Gives the bytes of a text in base64, hexadecimal, or uuencode.}
        description {
            Decodes the text DATA of one of the three forms of `binary encode`, the word after `decode`, and gives the bytes.

            With no option, white space in DATA is ignored. For `base64`, the missing `=` at the end is no error, and a character that is not of base64 ends the bytes. For `hex`, both cases of the digits are valid, and a last digit with no pair is dropped. `-strict` makes white space and a character of no meaning an error.

            The result is a byte string. Use `encoding convertfrom` to read it as text in an encoding.
        }
        returns {A byte string.}
        see {{binary encode} {encoding convertfrom}}
        argument DATA {
            type string
            summary {The text to decode.}
        }
        example {binary decode base64 aGVsbG8=} hello
        example {binary decode base64 aGVsbG8} hello -note {The missing = at the end is no error.}
        example {binary decode base64 "aGVs bG8="} hello
        example {binary decode hex 68656C6C6F} hello
        example {binary decode hex "68 65"} he
        example {binary decode uuencode [binary encode uuencode hello]} hello
        example {encoding convertfrom utf-8 [binary decode base64 w6k=]} é
        error {binary decode hex zz} {invalid hexadecimal digit "z" at position 0} {TCL BINARY DECODE INVALID} -tcl 8.6
        error {binary decode hex zz} {invalid hexadecimal digit "z" (U+00007A) at position 0} {TCL BINARY DECODE INVALID} -tcl 9.1
        error {binary decode bogus x} {unknown subcommand "bogus": must be base64, hex, or uuencode} {TCL LOOKUP SUBCOMMAND bogus}
        error {binary decode base64 -bogus x} {bad option "-bogus": must be -strict} {TCL LOOKUP INDEX option -bogus}
        option -strict {
            type flag
            summary {Makes white space and each character of no meaning an error.}
            description {With `-strict`, each character of DATA must be of the form, so white space and a newline are errors too. The message names the character and its position from 0.}
            example {binary decode base64 -strict aGVsbG8=} hello
            example {binary decode hex -strict 6869} hi
            error {binary decode base64 -strict "aGVs bG8="} {invalid base64 character " " at position 4} {TCL BINARY DECODE INVALID} -tcl 8.6
            error {binary decode base64 -strict "aGVs bG8="} {invalid base64 character " " (U+000020) at position 4} {TCL BINARY DECODE INVALID} -tcl 9.1
            error {binary decode base64 -strict a!} {invalid base64 character "!" at position 1} {TCL BINARY DECODE INVALID} -tcl 8.6
            error {binary decode base64 -strict a!} {invalid base64 character "!" (U+000021) at position 1} {TCL BINARY DECODE INVALID} -tcl 9.1
            error {binary decode hex -strict "68 65"} {invalid hexadecimal digit " " at position 2} {TCL BINARY DECODE INVALID} -tcl 8.6
            error {binary decode hex -strict "68 65"} {invalid hexadecimal digit " " (U+000020) at position 2} {TCL BINARY DECODE INVALID} -tcl 9.1
        }
    }
}
