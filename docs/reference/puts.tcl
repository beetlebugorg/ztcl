# The command reference: puts. The format is in
# docs/dev/reference-format.md.

command puts {
    area io
    since 1.0.0-beta.1
    flags {--root . --allow channels,file}
    synopsis {puts ?-nonewline? ?CHAN? STRING}
    summary {Writes a string and a newline to a channel, by default the standard output.}
    description {
        Writes STRING and a newline to CHAN. With no CHAN, the channel is `stdout`. The channel must be open for writing. The text goes through the encoding and the translation of the channel: a newline is `\r\n` in a file on Windows by default, and `\n` elsewhere.

        The data goes to the buffer of the channel, and out to the file with `flush`, `close`, a full buffer, or the end of a line with `-buffering line`. `stdout` has `-buffering line`, so it writes each line at its end.

        `puts` needs no capability. In an interpreter with no `channels`, the text goes to the output callback of the host, and `stdout` and `stderr` are the only channel names. The `ztcl` program writes that text to its standard output, also the text of `stderr`.
    }
    returns {An empty string.}
    see {gets flush fconfigure writeFile {chan puts}}
    argument CHAN {
        type channel
        optional
        default stdout
        summary {The channel to write to.}
    }
    argument STRING {
        type string
        summary {The text to write.}
    }
    example {puts "buy milk"} {} -output "buy milk\n"
    example {puts stdout hello} {} -output "hello\n"
    example {
        set f [open a.txt w]
        fconfigure $f -translation lf
        puts $f hello
        close $f
        file size a.txt
    } 6 -note {Five letters and a newline.}
    example {set f [open a.txt a]; puts $f again; close $f; set f [open a.txt]; set d [read $f]; close $f; set d} "hello\nagain\n"
    error {
        set f [open a.txt]
        catch {puts $f x} m
        close $f
        error [regsub {file\d+} $m fileN]
    } {channel "fileN" wasn't opened for writing} NONE -note {The example puts fileN in place of the name of the channel, since the name changes from run to run.}
    error {puts nochan hi} {can not find channel named "nochan"} NONE
    error {puts -bogus hi} {can not find channel named "-bogus"} NONE -note {With two words, the first one is the channel.}
    error {puts} {wrong # args: should be "puts ?-nonewline? ?channelId? string"} {TCL WRONGARGS} -tcl 8.6
    error puts {wrong # args: should be "puts ?-nonewline? ?channel? string"} {TCL WRONGARGS} -tcl 9.1
    error {puts a b c d} {wrong # args: should be "puts ?-nonewline? ?channelId? string"} {TCL WRONGARGS} -tcl 8.6
    error {puts a b c d} {wrong # args: should be "puts ?-nonewline? ?channel? string"} {TCL WRONGARGS} -tcl 9.1

    option -nonewline {
        type flag
        summary {Writes no newline after the string.}
        description {Writes STRING as it is, with no newline at its end. The option has no prefix form: with two words, `-nonew` is the name of a channel.}
        example {puts -nonewline "no newline"} {} -output {no newline}
        example {
            set f [open b.txt w]
            puts -nonewline $f abc
            close $f
            file size b.txt
        } 3
        error {puts -nonew x} {can not find channel named "-nonew"} NONE
    }
}
