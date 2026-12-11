# The command reference: eof. The format is in
# docs/dev/reference-format.md.

command eof {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {eof CHAN}
    summary {Tells whether the last read of a channel reached the end of its input.}
    description {
        Gives 1 when the last read of CHAN reached the end of the input, and 0 else. A new channel gives 0 also on an empty file: `eof` is 1 only after a `gets` or a `read` found the end. A `seek` sets it back to 0.

        `gets` gives an empty string for an empty line and for the end, so `eof` tells the two apart. A handler of `fileevent ... readable` checks `eof` and closes the channel at the end.

        A new interpreter has no `eof`: the host turns on the capability `channels`.
    }
    returns {1 or 0.}
    see {gets read fblocked fileevent {chan eof}}
    argument CHAN {
        type channel
        summary {The channel to test.}
    }
    example {
        set f [open a.txt w]; puts $f line; close $f
        set f [open a.txt]
        set r [list [eof $f] [gets $f] [eof $f] [gets $f] [eof $f]]
        close $f
        set r
    } {0 line 0 {} 1} -note {The second gets finds the end.}
    example {
        set f [open a.txt]
        read $f
        set r [eof $f]
        seek $f 0
        lappend r [eof $f]
        close $f
        set r
    } {1 0}
    error {eof nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {eof} {wrong # args: should be "eof channelId"} {TCL WRONGARGS} -tcl 8.6
    error eof {wrong # args: should be "eof channel"} {TCL WRONGARGS} -tcl 9.1
}
