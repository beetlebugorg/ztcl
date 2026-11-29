# The command reference: seek. The format is in
# docs/dev/reference-format.md.

command seek {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {seek CHAN OFFSET ?ORIGIN?}
    summary {Moves the place of the next read or write of a channel.}
    description {
        Moves the place of the next read or write of CHAN to OFFSET bytes from ORIGIN. OFFSET is a count of bytes. A seek writes the data of the output buffer first, drops the data of the input buffer, and sets `eof` back to 0.

        A place past the end of the file is valid: a read there gives the end, and a write there makes the file longer. A place before the start is an error. A channel with no places, such as a socket, gives an error.

        A new interpreter has no `seek`: the host turns on the capability `channels`.
    }
    returns {An empty string.}
    see {tell read eof {chan seek}}
    argument CHAN {
        type channel
        summary {The channel to move, a file.}
    }
    argument OFFSET {
        type integer
        summary {The count of bytes from ORIGIN, negative to go back.}
    }
    argument ORIGIN {
        type keyword
        optional
        default start
        values {start current end}
        summary {The place that OFFSET counts from.}
        choice start {The start of the file.}
        choice current {The current place.}
        choice end {The end of the file.}
    }
    example {
        set f [open a.txt w]; fconfigure $f -translation lf; puts $f "hello\nworld"; close $f
        set f [open a.txt]
        seek $f 2
        set r [gets $f]
        close $f
        set r
    } llo
    example {set f [open a.txt]; seek $f -3 end; set r [read $f]; close $f; set r} "ld\n"
    example {set f [open a.txt]; read $f 2; seek $f 1 current; set r [read $f 2]; close $f; set r} lo
    example {set f [open a.txt]; seek $f 100; set r [list [tell $f] [read $f] [eof $f]]; close $f; set r} {100 {} 1} -note {A place past the end is valid.}
    error {set f [open a.txt]; catch {seek $f 0 bogus} m o; close $f; return -options $o $m} {bad origin "bogus": must be start, current, or end} {TCL LOOKUP INDEX origin}
    error {set f [open a.txt]; catch {seek $f x} m o; close $f; return -options $o $m} {expected integer but got "x"} {TCL VALUE NUMBER}
    error {set f [open a.txt]; catch {seek $f -100} m o; close $f; return -options $o [regsub {file\d+} $m fileN]} {error during seek on "fileN": input/output error} {POSIX EIO {input/output error}} -note {A place before the start. The example puts fileN in place of the name of the channel.}
    error {seek nochan 0} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {seek} {wrong # args: should be "seek channelId offset ?origin?"} {TCL WRONGARGS}
}
