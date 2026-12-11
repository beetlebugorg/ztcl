# The command reference: read. The format is in
# docs/dev/reference-format.md.

command read {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {read ?-nonewline? CHAN}
    synopsis {read CHAN COUNT}
    summary {Reads characters from a channel: a count of them, or all to the end of the input.}
    description {
        With COUNT, `read` reads up to COUNT characters of CHAN. It gives fewer at the end of the input, and an empty string after the end. With no COUNT, it reads each character to the end of the input. COUNT counts characters after the decoding of the encoding of the channel, or bytes with the encoding `binary`.

        `-nonewline` removes one newline at the end of the data, when the data ends in one.

        The translation of the channel makes each line end `\n`. On a channel that does not block, `read` gives the data that is there, and `fblocked` tells whether it stopped for lack of data.

        A new interpreter has no `read`: the host turns on the capability `channels`.
    }
    returns {The characters that `read` read.}
    see {gets readFile eof fconfigure {chan read}}
    argument CHAN {
        type channel
        summary {The channel to read, open for reading.}
    }
    argument COUNT {
        type {integer, 0 or more}
        optional
        summary {The most characters to read.}
    }
    example {set f [open t.txt w]; puts $f "hello\nworld"; close $f} {}
    example {set f [open t.txt]; set d [read $f]; close $f; set d} "hello\nworld\n"
    example {set f [open t.txt]; set d [read $f 3]; close $f; set d} hel
    example {set f [open t.txt]; set r [list [read $f 100] [read $f 5] [eof $f]]; close $f; set r} "{hello\nworld\n} {} 1" -note {The first read stops at the end, and the next one gives an empty string.}
    example {set f [open t.txt]; set n [read $f 0]; close $f; set n} {}
    error {set f [open t.txt]; catch {read $f -1} m; close $f; error $m} {expected non-negative integer but got "-1"} NONE
    error {set f [open t.txt]; catch {read $f abc} m; close $f; error $m} {expected non-negative integer but got "abc"} NONE
    error {read nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {read} {wrong # args: should be "read channelId ?numChars?" or "read ?-nonewline? channelId"} {TCL WRONGARGS} -tcl 8.6
    error read {wrong # args: should be "read channel ?numChars?" or "read ?-nonewline? channel"} {TCL WRONGARGS} -tcl 9.1
    error {read stdin 3 4} {wrong # args: should be "read channelId ?numChars?" or "read ?-nonewline? channelId"} {TCL WRONGARGS} -tcl 8.6
    error {read stdin 3 4} {wrong # args: should be "read channel ?numChars?" or "read ?-nonewline? channel"} {TCL WRONGARGS} -tcl 9.1

    option -nonewline {
        type flag
        summary {Removes the last newline of the data.}
        description {Removes one `\n` at the end of the data. Data with no newline at its end stays as it is, and so does each newline before the last one.}
        example {set f [open t.txt]; set d [read -nonewline $f]; close $f; set d} "hello\nworld"
        example {
            set f [open n.txt w]; puts $f "x\n"; close $f
            set f [open n.txt]; set d [read -nonewline $f]; close $f
            string length $d
        } 2 -note {The data is x and two newlines, and only the last newline goes.}
        error {set f [open t.txt]; catch {read $f -nonewline} m; close $f; error $m} {expected non-negative integer but got "-nonewline"} NONE -note {The option goes before the channel.}
    }
}
