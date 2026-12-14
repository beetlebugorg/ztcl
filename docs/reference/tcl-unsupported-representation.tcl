# The command reference: tcl::unsupported::representation. The format is
# in docs/dev/reference-format.md.

command tcl::unsupported::representation {
    area introspection
    since 1.0.0-beta.21
    synopsis {tcl::unsupported::representation VALUE}
    summary {Tells the kind of a value and whether it keeps a string form.}
    description {
        Gives one line in the form of Tcl: `value is a KIND with a refcount of N, object pointer at P, internal representation I, string representation "S"`. KIND is `pure string`, `int`, `double`, `list`, `bytearray`, or `tensor`. A value with no string form gives `no string representation` at the end. A string form of more than 16 bytes shows its first 13 bytes, cut at a character, and `...`.

        A value of ztcl has no refcount and no fixed address, and a script gives the same output on each run, so the refcount is always 1 and each pointer is `0x0`. A string that looks like a number stays a `pure string` until a command reads it as a number. ztcl has no `dict`, `arithseries`, or `bignum` kind: those values are a `list` or a `pure string`.

        The command is in the namespace `tcl::unsupported` because Tcl does not promise to keep it. Use it to check the kind of a value in a test, not in a program.
    }
    returns {One line of text.}
    see {{string is} {info cmdtype}}
    argument VALUE {
        type {any}
        summary {The value to describe.}
    }
    example {
        tcl::unsupported::representation abc
    } {value is a pure string with a refcount of 1, object pointer at 0x0, string representation "abc"}
    example {
        tcl::unsupported::representation [expr {6 * 7}]
    } {value is a int with a refcount of 1, object pointer at 0x0, internal representation 0x2a:0x0, no string representation}
    example {
        lindex [tcl::unsupported::representation [list a b c]] 3
    } list
    error {tcl::unsupported::representation} {wrong # args: should be "tcl::unsupported::representation value"} {TCL WRONGARGS}
}
