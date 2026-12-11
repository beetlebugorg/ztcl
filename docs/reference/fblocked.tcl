# The command reference: fblocked. The format is in
# docs/dev/reference-format.md.

command fblocked {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file,event,socket}
    synopsis {fblocked CHAN}
    summary {Tells whether the last read of a channel stopped for lack of data.}
    description {
        Gives 1 when the last `gets` or `read` of CHAN stopped because the data was not there yet, and 0 else. It is for a channel that does not block (`fconfigure -blocking 0`): there `gets` gives -1 both at the end of the input and for a line that is not full, and `fblocked` and `eof` tell the two apart.

        A channel that blocks, such as a file, gives 0.

        A new interpreter has no `fblocked`: the host turns on the capability `channels`.
    }
    returns {1 or 0.}
    see {gets read eof fileevent fconfigure {chan blocked}}
    argument CHAN {
        type channel
        summary {The channel to test.}
    }
    example {
        set srv [socket -server {apply {{c a p} {
            puts -nonewline $c par; flush $c; set ::conn $c
        }}} -myaddr 127.0.0.1 0]
        set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        fconfigure $s -blocking 0
        fileevent $s readable {set ::ready 1}
        vwait ready
        set r [list [gets $s line] [fblocked $s] [eof $s]]
        close $s; close $conn; close $srv
        set r
    } {-1 1 0} -note {The server sent part of a line with no newline.}
    example {set f [open a.txt w]; puts $f x; close $f; set f [open a.txt]; gets $f; set r [fblocked $f]; close $f; set r} 0
    error {fblocked nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {fblocked} {wrong # args: should be "fblocked channelId"} {TCL WRONGARGS} -tcl 8.6
    error fblocked {wrong # args: should be "fblocked channel"} {TCL WRONGARGS} -tcl 9.1
}
