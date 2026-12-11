# The command reference: close. The format is in
# docs/dev/reference-format.md.

command close {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file,event,socket}
    synopsis {close CHAN ?DIRECTION?}
    summary {Writes what is left in the buffer of a channel and closes it.}
    description {
        Writes the data that waits in the buffer of CHAN, and closes the channel. After `close`, the name of the channel is gone, and each command on it is an error. The handlers of `fileevent` of the channel go away.

        DIRECTION `read` or `write` closes one side of a channel that reads and writes, such as a socket or a pipeline: `close $s write` sends the end of the input to the peer, and the channel can still read. Closing the only side of a channel closes the whole channel. A side that the channel does not have is an error.

        `stdin`, `stdout`, and `stderr` can be closed too.
    }
    returns {An empty string.}
    see {open flush socket {chan close}}
    argument CHAN {
        type channel
        summary {The channel to close.}
    }
    argument DIRECTION {
        type keyword
        optional
        values {read write}
        summary {The one side of the channel to close.}
        choice read {Closes the read side.}
        choice write {Closes the write side, and sends the end of the data.}
    }
    example {
        set f [open a.txt w]
        puts -nonewline $f hello
        close $f
        file size a.txt
    } 5 -note {close writes the buffer to the file.}
    example {set f [open a.txt]; close $f; expr {$f in [file channels]}} 0
    example {set f [open a.txt]; close $f read} {} -note {The read side is the only side, so the channel closes.}
    example {
        set srv [socket -server {apply {{c a p} {
            fileevent $c readable [list apply {{c} {
                set d [read $c]
                if {[eof $c]} { puts -nonewline $c "got $d"; close $c }
            }} $c]
        }}} -myaddr 127.0.0.1 0]
        set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        puts -nonewline $s hello
        close $s write
        fileevent $s readable {set ::reply [read $::s]}
        vwait reply
        close $s; close $srv
        set reply
    } {got hello} -note {The server reads to the end of the data, and the client reads the reply after its half-close.}
    error {set f [open a.txt]; close $f; catch {close $f} m; error [regsub {file\d+} $m fileN]} {can not find channel named "fileN"} NONE -note {The example puts fileN in place of the name of the channel, since the name changes from run to run.}
    error {set f [open a.txt]; close $f write} {Half-close of write-side not possible, side not opened or already closed} NONE
    error {close stdin bogus} {bad direction "bogus": must be read or write} {TCL LOOKUP INDEX direction}
    error {close nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {close} {wrong # args: should be "close channelId ?direction?"} {TCL WRONGARGS} -tcl 8.6
    error close {wrong # args: should be "close channel ?direction?"} {TCL WRONGARGS} -tcl 9.1
}
