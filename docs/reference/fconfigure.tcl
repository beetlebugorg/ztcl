# The command reference: fconfigure. The format is in
# docs/dev/reference-format.md.

command fconfigure {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file,event,socket}
    synopsis {fconfigure CHAN}
    synopsis {fconfigure CHAN OPTION}
    synopsis {fconfigure CHAN OPTION VALUE ?OPTION VALUE ...?}
    summary {Gives or sets the options of a channel: buffering, blocking, encoding, and line ends.}
    description {
        With no OPTION, `fconfigure` gives a dict of each option of CHAN and its value. With one OPTION, it gives the value of that option. With pairs of options and values, it sets each one in order and gives an empty string. `chan configure` is the same command.

        Each channel has `-blocking`, `-buffering`, `-buffersize`, `-encoding`, `-eofchar`, and `-translation`, and in Tcl 9.1 also `-profile`. A socket also has `-sockname` and `-peername` (only `-sockname` for a server), and in Tcl 9.1 also `-keepalive` and `-nodelay`. A serial port has these options too:

        - `-mode BAUD,PARITY,DATA,STOP`: the baud, the parity (`n`, `o`, `e`, `m`, or `s`), the data bits (5 to 8), and the stop bits (1 or 2), such as `115200,n,8,1`. Linux accepts any baud. macOS has no `m` or `s`.
        - `-handshake TYPE`: the flow control: `none`, `rtscts`, `xonxoff`, or `dtrdsr` (Windows only). A read gives no value.
        - `-xchar {XON XOFF}`: the two characters of `xonxoff`.
        - `-ttycontrol {SIGNAL VALUE ...}`: sets the lines `RTS`, `DTR`, and `BREAK`, such as `{DTR 0 RTS 1}`. A read gives no value.
        - `-ttystatus`: read only, a dict of the lines `CTS`, `DSR`, `RING`, and `DCD`.
        - `-queue`: read only, the counts of bytes in the input queue and the output queue of the system.

        In Tcl 9.1, a terminal also has `-inputmode`, `-winsize`, and `-closemode`. A terminal is a serial port, the file of a terminal such as `/dev/tty`, or a standard channel of the process that is a terminal. A standard channel then has the options of a serial port too. On Windows, a console input has only `-inputmode`, a console output has only `-winsize`, and a serial port has only `-closemode`.

        The examples of this page do not cover a serial port or a terminal.

        An option of a channel that reads and writes, such as `-translation` of a socket, can have two values: one for the read side and one for the write side. A query of such a channel gives the two values, and a query of a channel with one side gives one value.

        A new interpreter has no `fconfigure`: the host turns on the capability `channels`.
    }
    returns {A dict of each option and its value, the value of one option, or an empty string when the call sets options.}
    see {open socket encoding {chan configure}}
    release {Tcl 9.1 has the option `-profile`, and its error messages name it in the list of the options. A socket of Tcl 9.1 has `-keepalive` and `-nodelay`, and a terminal has `-inputmode`, `-winsize`, and `-closemode`. The option `-eofchar` of Tcl 9.1 takes no list of two characters.}
    argument CHAN {
        type channel
        summary {The channel.}
    }
    argument OPTION {
        type option
        optional
        summary {The name of an option, such as `-translation`.}
    }
    argument VALUE {
        type string
        optional
        summary {The new value of the option before it.}
    }
    example {set f [open a.txt w]; puts $f hi; close $f} {}
    example {set f [open a.txt]; set o [fconfigure $f]; close $f; set o} {-blocking 1 -buffering full -buffersize 4096 -encoding utf-8 -eofchar {} -profile strict -translation auto} -tcl 9.1
    example {set f [open a.txt]; set o [fconfigure $f]; close $f; set o} {-blocking 1 -buffering full -buffersize 4096 -encoding utf-8 -eofchar {} -translation auto} -tcl 8.6
    example {set f [open a.txt]; set o [fconfigure $f -encoding]; close $f; set o} utf-8
    example {set f [open a.txt]; fconfigure $f -encoding binary -buffering none; set o [list [fconfigure $f -encoding] [fconfigure $f -buffering]]; close $f; set o} {binary none} -tcl 8.6
    example {set f [open a.txt]; fconfigure $f -encoding iso8859-1 -buffering none; set o [list [fconfigure $f -encoding] [fconfigure $f -buffering]]; close $f; set o} {iso8859-1 none} -tcl 9.1
    error {set f [open a.txt]; catch {fconfigure $f -bogus} m; close $f; error $m} {bad option "-bogus": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat} NONE -tcl 9.1
    error {set f [open a.txt]; catch {fconfigure $f -bogus} m; close $f; error $m} {bad option "-bogus": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation} NONE -tcl 8.6
    error {set f [open a.txt]; catch {fconfigure $f -mode 9600,n,8,1} m; close $f; error $m} {bad option "-mode": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation} NONE -tcl 9.1 -note {A file has no serial options.}
    error {set f [open a.txt]; catch {fconfigure $f -blocking 0 -buffering} m o; close $f; return -options $o $m} {wrong # args: should be "fconfigure channelId ?-option value ...?"} {TCL WRONGARGS} -note {The last option has no value.} -tcl 8.6
    error {set f [open a.txt]; catch {fconfigure $f -blocking 0 -buffering} m o; close $f; return -options $o $m} {wrong # args: should be "fconfigure channel ?-option value ...?"} {TCL WRONGARGS} -note {The last option has no value.} -tcl 9.1
    error {fconfigure nochan} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {fconfigure} {wrong # args: should be "fconfigure channelId ?-option value ...?"} {TCL WRONGARGS} -tcl 8.6
    error fconfigure {wrong # args: should be "fconfigure channel ?-option value ...?"} {TCL WRONGARGS} -tcl 9.1

    option -blocking {
        value BOOLEAN
        type boolean
        default 1
        summary {Says whether a read or a write waits for the data.}
        description {With 1, `gets`, `read`, and `puts` wait until they can finish. With 0, a read gives the data that is there now, `gets` gives -1 for a line that is not full, and `fblocked` tells why. Use 0 with `fileevent` on sockets and pipelines.}
        example {set f [open a.txt]; fconfigure $f -blocking 0; set r [fconfigure $f -blocking]; close $f; set r} 0
        example {set f [open a.txt]; set r [fconfigure $f -blocking]; close $f; set r} 1
        error {set f [open a.txt]; catch {fconfigure $f -blocking x} m o; close $f; return -options $o $m} {expected boolean value but got "x"} {TCL VALUE BOOLEAN}
    }
    option -buffering {
        value MODE
        type keyword
        values {full line none}
        summary {Says when the data of the output buffer goes out.}
        description {With `full`, the data goes out when the buffer is full, with `flush`, and with `close`. With `line`, it also goes out at the end of each line. With `none`, each write goes out at once. A file and a socket start with `full`, and `stdout` with `line`.}
        choice full {Writes when the buffer is full.}
        choice line {Writes at the end of each line.}
        choice none {Writes each write at once.}
        example {
            set f [open b.txt w]
            fconfigure $f -buffering line
            puts $f hello
            set n [expr {[file size b.txt] > 0}]
            close $f
            set n
        } 1 -note {The line went out with no flush.}
        example {fconfigure stdout -buffering} line
        error {set f [open a.txt]; catch {fconfigure $f -buffering x} m; close $f; error $m} {bad value for -buffering: must be one of full, line, or none} NONE
    }
    option -buffersize {
        value SIZE
        type integer
        default 4096
        summary {Sets the size of the buffers of the channel, in bytes.}
        description {The size of the buffers of the channel. A size above 1,048,576 bytes is 1,048,576.}
        example {set f [open a.txt]; fconfigure $f -buffersize 10; set r [fconfigure $f -buffersize]; close $f; set r} 10
        example {set f [open a.txt]; fconfigure $f -buffersize 99999999; set r [fconfigure $f -buffersize]; close $f; set r} 1048576
        error {set f [open a.txt]; catch {fconfigure $f -buffersize x} m o; close $f; return -options $o $m} {expected integer but got "x"} {TCL VALUE NUMBER} -tcl 9.1
        error {set f [open a.txt]; catch {fconfigure $f -buffersize x} m o; close $f; return -options $o $m} {expected integer but got "x"} {TCL VALUE INTEGER} -tcl 8.6
    }
    option -encoding {
        value NAME
        type {encoding name}
        default utf-8
        summary {Sets the encoding between the characters of the script and the bytes of the channel.}
        description {A write encodes each character to bytes, and a read decodes the bytes to characters. The names are those of `encoding names`: `utf-8`, `ascii`, `iso8859-1`, `unicode`, and `identity`, and also `binary` and each encoding file of `encoding dirs`. With `binary`, each byte is one character from U+0000 to U+00FF. Setting `-translation binary` also sets `-encoding binary`.}
        example {set f [open e.txt w]; fconfigure $f -encoding iso8859-1; puts -nonewline $f "é"; close $f; file size e.txt} 1
        example {set f [open e.txt w]; fconfigure $f -encoding utf-8; puts -nonewline $f "é"; close $f; file size e.txt} 2
        example {set f [open e.txt]; fconfigure $f -encoding binary; set r [scan [read $f 1] %c]; close $f; set r} 195 -tcl 8.6 -note {The first byte of é in UTF-8.}
        example {set f [open e.txt]; fconfigure $f -encoding iso8859-1; set r [scan [read $f 1] %c]; close $f; set r} 195 -tcl 9.1 -note {The first byte of é in UTF-8. Tcl 9.1 has no encoding binary: iso8859-1 reads each byte as one character.}
        error {set f [open a.txt]; catch {fconfigure $f -encoding nope} m o; close $f; return -options $o $m} {unknown encoding "nope"} {TCL LOOKUP ENCODING nope}
    }
    option -translation {
        value MODE
        type {keyword, or a list of two}
        summary {Sets the line ends of the channel.}
        description {
            A read changes the line ends of MODE to `\n`, and a write changes each `\n` to the line end of MODE. `auto` on a read accepts `\n`, `\r\n`, and `\r`. On a write, `auto` and `platform` are `\r\n` on Windows and `\n` elsewhere. A file starts with `auto` for reading and with the line end of the platform for writing.

            `binary` is `lf` with the encoding `binary` and no `-eofchar`. A query gives `lf` after it. A list of two values sets the read side and the write side of a channel with two sides, and a channel with one side keeps the first value.
        }
        choice auto {Reads each line end, and writes the line end of the platform.}
        choice lf {The line end is \n.}
        choice crlf {The line end is \r\n.}
        choice cr {The line end is \r.}
        choice binary {No change of the data: lf with the encoding binary.}
        choice platform {The line end of the platform.}
        example {set f [open t.txt w]; fconfigure $f -translation crlf; puts $f x; close $f; file size t.txt} 3
        example {set f [open t.txt w]; fconfigure $f -translation lf; puts $f x; close $f; file size t.txt} 2
        example {set f [open t.txt]; fconfigure $f -translation binary; set r [list [fconfigure $f -translation] [fconfigure $f -encoding]]; close $f; set r} {lf binary} -tcl 8.6
        example {set f [open t.txt]; fconfigure $f -translation binary; set r [list [fconfigure $f -translation] [fconfigure $f -encoding]]; close $f; set r} {lf iso8859-1} -tcl 9.1
        error {set f [open a.txt]; catch {fconfigure $f -translation x} m; close $f; error $m} {bad value for -translation: must be one of auto, binary, cr, lf, crlf, or platform} NONE
    }
    option -eofchar {
        value CHAR
        type {character, or a list of two}
        default {}
        summary {Sets a character that ends the input of a read.}
        description {A read stops at CHAR as at the end of the file, and `eof` is then 1. An empty value, the default, has no such character. In Tcl 8.6, a list of two sets the read side and the write side of a channel with two sides. In Tcl 9.1, the option is for the read side only: CHAR is one ASCII character, and the only list is one character and an empty element, such as `{Z {}}` (TIP 646).}
        example {
            set f [open z.txt w]; puts -nonewline $f "abc\x1adef"; close $f
            set f [open z.txt]
            fconfigure $f -eofchar \x1a
            set r [list [read $f] [eof $f]]
            close $f
            set r
        } {abc 1}
        example {set f [open a.txt]; set r [fconfigure $f -eofchar]; close $f; set r} {}
        example {set f [open a.txt]; fconfigure $f -eofchar {Z {}}; set r [fconfigure $f -eofchar]; close $f; set r} Z -tcl 9.1
        error {set f [open a.txt]; catch {fconfigure $f -eofchar {a b}} m; close $f; error $m} {bad value for -eofchar: must be non-NUL ASCII character} NONE -tcl 9.1
        error {set f [open a.txt]; catch {fconfigure $f -eofchar {a b c}} m; close $f; error $m} {bad value for -eofchar: should be a list of zero, one, or two elements} NONE -tcl 8.6
    }
    option -profile {
        value NAME
        type keyword
        default strict
        tcl 9.1
        values {strict replace tcl8}
        summary {Says what a read or a write does with data that the encoding cannot convert.}
        description {With `strict`, a read of bytes that are not valid in the encoding, such as a bad UTF-8 sequence, is an error of the read. With `replace`, each bad byte reads as U+FFFD. With `tcl8`, each bad byte reads as the character of its value, as Tcl 8.6 does. The option is in Tcl 9.1 only.}
        choice strict {A bad sequence is an error.}
        choice replace {A bad sequence becomes U+FFFD.}
        choice tcl8 {A bad byte becomes the character of its value.}
        example {set f [open bad.txt wb]; puts -nonewline $f "ab\xE9cd"; close $f; set f [open bad.txt]; set r [catch {read $f}]; close $f; set r} 1 -note {The byte E9 and then c is not valid UTF-8.}
        example {set f [open bad.txt]; fconfigure $f -profile replace; set r [scan [string index [read $f] 2] %c]; close $f; set r} 65533
        example {set f [open bad.txt]; fconfigure $f -profile tcl8; set r [scan [string index [read $f] 2] %c]; close $f; set r} 233
        error {set f [open bad.txt]; catch {read $f} m o; close $f; return -options $o [regsub {file\d+} $m fileN]} {error reading "fileN": invalid or incomplete multibyte or wide character} {POSIX EILSEQ {invalid or incomplete multibyte or wide character}}
        error {set f [open a.txt]; catch {fconfigure $f -profile bogus} m o; close $f; return -options $o $m} {bad profile name "bogus": must be replace, strict, or tcl8} {TCL ENCODING PROFILE bogus}
    }
    option -stat {
        type dictionary
        tcl 9.1
        summary {Read only: the facts of the open file of a file channel, as `file stat` gives them.}
        description {A dictionary with the keys `dev`, `ino`, `nlink`, `uid`, `gid`, `size`, `atime`, `mtime`, `ctime`, `mode`, and `type`, read from the open file. Only a file channel has it, and only its name gives it: the list of each option leaves it out, and it cannot be set. The option is in Tcl 9.1 only.}
        example {set f [open a.txt w]; fconfigure $f -buffering none; puts -nonewline $f hello; set r [dict get [fconfigure $f -stat] size]; close $f; set r} 5
        example {set f [open a.txt]; set r [lsearch [fconfigure $f] -stat]; close $f; set r} -1 -note {The list of each option leaves it out.}
        error {set f [open a.txt]; catch {fconfigure $f -stat 1} m; close $f; error $m} {bad option "-stat": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation} NONE -note {It cannot be set.}
    }
    option -inputmode {
        value MODE
        type keyword
        tcl 9.1
        values {normal password raw reset}
        summary {Sets how a terminal gives the keys of the user to the script.}
        description {A query gives `normal`, `password`, or `raw`. `open` puts a terminal in `raw`, and a close with no set of `-inputmode` leaves it so. After a set, the close of the channel puts back the settings from before the channel opened the terminal or set its first option. When another channel set the mode of the same terminal later, the close of that channel does it. The end of the program, also with an error, puts the first settings of the terminal back. A program that a signal ends does not. MODE can be a start of a name in any case, as in tclsh, where `r` is `raw`. The option is in Tcl 9.1 only (TIP 160), for a terminal of Unix and for a console input of Windows.}
        choice normal {The terminal echoes the keys, edits the line, and gives each line at its end.}
        choice password {As `normal`, but the terminal shows no key except the newline.}
        choice raw {The terminal gives each key at once, with no echo, no line editing, and no signal for a key such as Ctrl-C. On Unix, it also writes a newline of the output with no carriage return.}
        choice reset {Puts back the first settings of the terminal: those from before the program opened it or set an option of it. In tclsh, `reset` on a terminal that `open` opened gives the raw mode of `open`.}
        example {set f [open a.txt]; set r [lsearch [fconfigure $f] -inputmode]; close $f; set r} -1 -note {A file has no input mode.}
        error {set f [open a.txt]; catch {fconfigure $f -inputmode raw} m; close $f; error $m} {bad option "-inputmode": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation} NONE -note {A file is no terminal.}
    }
    option -winsize {
        type {list of two}
        tcl 9.1
        summary {Read only: the count of columns and the count of rows of a terminal.}
        description {Gives a list of two integers: the columns and the rows. On Unix, the list of each option leaves it out, and only its name gives it. The option is in Tcl 9.1 only (TIP 160), for a terminal of Unix and for a console output of Windows.}
        example {set f [open a.txt]; set r [catch {fconfigure $f -winsize}]; close $f; set r} 1 -note {A file has no window.}
        error {set f [open a.txt]; catch {fconfigure $f -winsize} m; close $f; error $m} {bad option "-winsize": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat} NONE -note {A file is no terminal.}
    }
    option -closemode {
        value MODE
        type keyword
        default default
        tcl 9.1
        values {default discard drain}
        summary {Says what the close of a terminal does with the output that the system still holds.}
        description {The close first writes the buffer of the channel to the system. MODE is for the output that then waits in the system. The option is in Tcl 9.1 only (TIP 160), for a terminal of Unix and for a serial port of Windows.}
        choice default {The system does what it does by default.}
        choice discard {The close throws the output away.}
        choice drain {The close waits until the device has all the output, which can take a long time.}
        example {set f [open a.txt]; set r [lsearch [fconfigure $f] -closemode]; close $f; set r} -1 -note {A file has no close mode.}
        error {set f [open a.txt]; catch {fconfigure $f -closemode drain} m; close $f; error $m} {bad option "-closemode": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation} NONE -note {A file is no terminal.}
    }
    option -sockname {
        type {list of three}
        summary {Read only: the address, the host name, and the port of the local end of a socket.}
        description {Gives a list of three elements: the address, the name of the host of the address, and the port. On a server of port 0, the port is the one that the system chose. The host name comes from a reverse lookup of the address.}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set n [fconfigure $srv -sockname]
            close $srv
            list [lindex $n 0] [string is integer -strict [lindex $n 2]]
        } {127.0.0.1 1}
        error {set f [open a.txt]; catch {fconfigure $f -sockname} m; close $f; error $m} {bad option "-sockname": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat} NONE -tcl 9.1 -note {A file has no -sockname.}
    }
    option -peername {
        type {list of three}
        summary {Read only: the address, the host name, and the port of the other end of a socket.}
        description {Gives a list of three elements for the peer of a connection, as `-sockname` does for the local end. A server socket has no `-peername`.}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set port [lindex [fconfigure $srv -sockname] 2]
            set s [socket 127.0.0.1 $port]
            set p [fconfigure $s -peername]
            close $s; close $srv
            list [lindex $p 0] [expr {[lindex $p 2] == $port}]
        } {127.0.0.1 1}
        error {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            catch {fconfigure $srv -peername} m o
            close $srv
            return -options $o $m
        } {can't get peername: socket is not connected} {POSIX ENOTCONN {socket is not connected}} -tcl 8.6 -note {A server has no peer.}
        error {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            catch {fconfigure $srv -peername} m o
            close $srv
            return -options $o $m
        } {can't get peername: transport endpoint is not connected} {POSIX ENOTCONN {transport endpoint is not connected}} -tcl 9.1 -note {A server has no peer.}
    }
    option -keepalive {
        value BOOLEAN
        type boolean
        default 0
        tcl 9.1
        summary {Sends keepalive probes on an idle TCP connection: the option SO_KEEPALIVE of the socket.}
        description {With 1, the system sends a probe when the connection has been idle for some time, and closes the connection when the peer does not answer. The value is any boolean. A query reads the option from the socket. A server has the option too. The option is in Tcl 9.1 only (TIP 344).}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            set a [fconfigure $s -keepalive]
            fconfigure $s -keepalive yes
            set b [fconfigure $s -keepalive]
            close $s; close $srv
            list $a $b
        } {0 1}
        error {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            catch {fconfigure $srv -keepalive maybe} m
            close $srv
            error $m
        } {expected boolean value but got "maybe"} NONE
    }
    option -nodelay {
        value BOOLEAN
        type boolean
        default 0
        tcl 9.1
        summary {Sends each small write at once: the option TCP_NODELAY of the socket.}
        description {With 1, the system turns off the algorithm of Nagle, which holds a small write back until the peer acknowledges the data before it. Use it for a protocol of short requests and answers. The value is any boolean. A query reads the option from the socket. The option is in Tcl 9.1 only (TIP 344).}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            fconfigure $s -nodelay 1
            set r [fconfigure $s -nodelay]
            close $s; close $srv
            set r
        } 1
        error {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            catch {fconfigure $s -bogus 1} m
            close $s; close $srv
            error $m
        } {bad option "-bogus": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -keepalive, or -nodelay} NONE -note {The list of a set names the options that a socket can set.}
    }
}
