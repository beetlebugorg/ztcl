# The command reference: tell. The format is in
# docs/dev/reference-format.md.

command tell {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file,event,socket}
    synopsis {tell CHAN}
    summary {Gives the place of the next read or write of a channel, in bytes from the start.}
    description {
        Gives the place of the next read or write of CHAN, as a count of bytes from the start of the file. The place counts the data of the buffers, so it is the place that the script sees: after `gets` of a line, it is the start of the next line. A place of `tell` is a valid OFFSET of `seek`.

        A channel with no places, such as a socket, gives -1.

        A new interpreter has no `tell`: the host turns on the capability `channels`.
    }
    returns {A count of bytes, or -1.}
    see {seek {chan tell}}
    argument CHAN {
        type channel
        summary {The channel.}
    }
    example {
        set f [open a.txt w]; fconfigure $f -translation lf; puts $f "hello\nworld"; close $f
        set f [open a.txt]
        set r [tell $f]
        gets $f
        lappend r [tell $f]
        close $f
        set r
    } {0 6} -note {After gets, the place is the start of the next line.}
    example {set f [open a.txt]; read $f 3; set r [tell $f]; close $f; set r} 3
    example {set f [open a.txt]; seek $f 0 end; set r [tell $f]; close $f; set r} 12 -note {The file has two lines of six bytes.}
    example {
        set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
        set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        set r [tell $s]
        close $s; close $srv
        set r
    } -1 -note {A socket has no places.}
    error {tell nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {tell} {wrong # args: should be "tell channelId"} {TCL WRONGARGS} -tcl 8.6
    error tell {wrong # args: should be "tell channel"} {TCL WRONGARGS} -tcl 9.1
}
