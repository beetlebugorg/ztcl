# The command reference: flush. The format is in
# docs/dev/reference-format.md.

command flush {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {flush CHAN}
    summary {Writes the data in the buffer of a channel now.}
    description {
        Writes the data that waits in the buffer of CHAN to the file, the socket, or the pipeline. With `-buffering full`, the default of a file, the data of `puts` stays in the buffer until the buffer is full, `flush`, or `close`. Call `flush` before another program or another channel reads the file, and after a request on a socket.

        On a channel that blocks, `flush` waits until the data is out. The channel must be open for writing.

        A new interpreter has no `flush`: the host turns on the capability `channels`.
    }
    returns {An empty string.}
    see {puts close fconfigure {chan flush}}
    argument CHAN {
        type channel
        summary {The channel to write, open for writing.}
    }
    example {
        set f [open a.txt w]
        puts $f hello
        set before [file size a.txt]
        flush $f
        set after [expr {[file size a.txt] > 0}]
        close $f
        list $before $after
    } {0 1} -note {The line is in the buffer until flush.}
    example {flush stdout} {}
    error {
        set f [open a.txt]
        catch {flush $f} m
        close $f
        error [regsub {file\d+} $m fileN]
    } {channel "fileN" wasn't opened for writing} NONE -note {The example puts fileN in place of the name of the channel, since the name changes from run to run.}
    error {flush nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {flush} {wrong # args: should be "flush channelId"} {TCL WRONGARGS} -tcl 8.6
    error flush {wrong # args: should be "flush channel"} {TCL WRONGARGS} -tcl 9.1
}
