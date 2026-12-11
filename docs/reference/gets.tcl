# The command reference: gets. The format is in
# docs/dev/reference-format.md.

command gets {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {gets CHAN ?VARNAME?}
    summary {Reads one line from a channel.}
    description {
        Reads the next line of CHAN, with no newline at its end. The translation of the channel makes `\n`, `\r\n`, and `\r` one newline, as `fconfigure -translation` sets it.

        With no VARNAME, `gets` gives the line. At the end of the input it gives an empty string, so an empty line and the end look the same: check `eof` after it.

        With VARNAME, `gets` puts the line in the variable and gives the count of its characters, or -1 at the end of the input. A loop of `while {[gets $f line] >= 0}` reads each line. A last line with no newline is a line, and `eof` is 1 after it.

        On a channel that does not block, `gets` gives -1 when the data has no full line yet, and `fblocked` is then 1.

        A new interpreter has no `gets`: the host turns on the capability `channels`.
    }
    returns {The line, or the count of its characters with VARNAME: -1 at the end of the input.}
    see {read eof fblocked foreachLine fconfigure {chan gets}}
    argument CHAN {
        type channel
        summary {The channel to read, open for reading.}
    }
    argument VARNAME {
        type {variable name}
        optional
        summary {The variable for the line.}
    }
    example {
        set f [open t.txt w]; puts $f "a\nb"; close $f
        set f [open t.txt]; set n 0
        while {[gets $f line] >= 0} {incr n}
        close $f
        set n
    } 2
    example {
        set f [open t.txt w]; puts $f "one\n\nlast"; puts -nonewline $f tail; close $f
        set f [open t.txt]
        set r [list [gets $f] [gets $f line] $line [gets $f] [gets $f] [eof $f]]
        close $f
        set r
    } {one 0 {} last tail 1} -note {The second line is empty: its count is 0. The last line has no newline.}
    example {
        set f [open t.txt]
        set r [list [gets $f line] $line]
        close $f
        set r
    } {3 one}
    error {
        set f [open w.txt w]
        catch {gets $f} m
        close $f
        error [regsub {file\d+} $m fileN]
    } {channel "fileN" wasn't opened for reading} NONE -note {The example puts fileN in place of the name of the channel, since the name changes from run to run.}
    error {gets nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {gets} {wrong # args: should be "gets channelId ?varName?"} {TCL WRONGARGS} -tcl 8.6
    error gets {wrong # args: should be "gets channel ?varName?"} {TCL WRONGARGS} -tcl 9.1
}
