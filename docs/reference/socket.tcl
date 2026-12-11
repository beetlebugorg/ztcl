# The command reference: socket. The format is in
# docs/dev/reference-format.md.

command socket {
    area io
    since 1.0.0-beta.1
    capability socket
    flags {--allow channels,event,socket}
    synopsis {socket ?-myaddr ADDR? ?-myport PORT? ?-async? HOST PORT}
    synopsis {socket -server COMMAND ?-myaddr ADDR? PORT}
    summary {Opens a TCP connection, or makes a TCP server, and gives its channel.}
    description {
        With HOST and PORT, `socket` connects to a TCP server and gives a channel, such as `sock3`, that reads and writes the connection. Read it with `gets` and `read`, write it with `puts`, and `flush` each request: a socket starts with `-buffering full`.

        With `-server`, `socket` makes a server that listens on PORT and gives the channel of the server. For each new connection, the event loop calls COMMAND with three more words: the channel of the connection, the address of the client, and its port. The script must run the event loop, with `vwait`, for the server to take a connection. Close the channel of the server to stop it.

        PORT 0 asks the system for a free port: `fconfigure CHAN -sockname` gives it. A HOST can be a name or an address. Each address goes through the network policy of the host: the loopback addresses 127.0.0.0/8 and ::1 by default (`ztcl --net`). The policy checks each resolved address, the address of each connection, and each peer of a server. A server with no `-myaddr` listens on the loopback address under that policy. A server with `-myaddr NAME` listens on each address of NAME that the policy allows, such as 127.0.0.1 and ::1 for `localhost`, and its `-sockname` lists the address, the name, and the port of each. With `-async`, the connect tries each address of HOST in turn until one connects; `-sockname` and `-peername` are empty until then.

        A new interpreter has no `socket`: the host turns on the capability `socket`. The channel commands of the socket also need `channels`.
    }
    returns {The name of the channel of the connection or of the server.}
    see {fconfigure fileevent vwait close gets puts}
    difference {Each address goes through the network policy of the embedder, `loopback` by default. tclsh has no such policy.}
    argument HOST {
        type {host name or address}
        summary {The host of the server to connect to.}
    }
    argument PORT {
        type {integer, 0 to 65535}
        summary {The TCP port: of the server to connect to, or to listen on with `-server`.}
    }
    example {
        set srv [socket -server {apply {{c addr port} {
            puts $c "hello $addr"; close $c
        }}} -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $srv -sockname] 2]
        set s [socket 127.0.0.1 $port]
        fileevent $s readable {set ::line [gets $::s]}
        vwait line
        close $s; close $srv
        set line
    } {hello 127.0.0.1}
    example {
        set srv [socket -server {apply {{c addr port} {
            fconfigure $c -buffering line
            fileevent $c readable [list apply {{c} {
                if {[gets $c line] < 0} { close $c } else { puts $c [string toupper $line] }
            }} $c]
        }}} -myaddr 127.0.0.1 0]
        set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
        puts $s "buy milk"; flush $s
        fileevent $s readable {set ::reply [gets $::s]}
        vwait reply
        close $s; close $srv
        set reply
    } {BUY MILK} -note {A server that answers each line.}
    error {socket 10.1.2.3 80} {couldn't open socket: the network policy does not allow the host "10.1.2.3"} {ZTCL NET DENIED}
    error {socket 127.0.0.1 1} {couldn't open socket: connection refused} {POSIX ECONNREFUSED {connection refused}} -note {No server listens on port 1.}
    error {socket 127.0.0.1 abc} {expected integer but got "abc"} NONE
    error {socket 127.0.0.1 99999} {couldn't open socket: port number too high} NONE
    error {socket -bogus 1 2} {bad option "-bogus": must be -async, -myaddr, -myport, or -server} {TCL LOOKUP INDEX option} -tcl 8.6
    error {socket -bogus 1 2} {bad option "-bogus": must be -async, -backlog, -myaddr, -myport, -reuseaddr, -reuseport, or -server} {TCL LOOKUP INDEX option} -tcl 9.1
    error {socket 127.0.0.1} {wrong # args: should be "socket ?-myaddr addr? ?-myport myport? ?-async? host port" or "socket -server command ?-myaddr addr? port"} {TCL WRONGARGS} -tcl 8.6
    error {socket 127.0.0.1} {wrong # args: should be "socket ?-async? ?-myaddr addr? ?-myport myport? host port" or "socket -server command ?-backlog count? ?-myaddr addr? ?-reuseaddr boolean? ?-reuseport boolean? port"} {TCL WRONGARGS} -tcl 9.1

    option -server {
        value COMMAND
        type {command prefix}
        summary {Makes a server that calls COMMAND for each new connection.}
        description {COMMAND runs at the top level from the event loop, with the channel, the address, and the port of the client as three more words. The channel of a connection starts with the options of a socket: set `-buffering` or `-blocking` in COMMAND. `-async` and `-myport` do not go with `-server`.}
        example {
            set srv [socket -server {apply {{c addr port} {
                set ::got [list $addr [string is integer -strict $port]]
                close $c
            }}} -myaddr 127.0.0.1 0]
            set s [socket 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            vwait got
            close $s; close $srv
            set got
        } {127.0.0.1 1}
        example {set srv [socket -server x 0]; set a [lindex [fconfigure $srv -sockname] 0]; close $srv; set a} 127.0.0.1 -note {With the policy loopback, a server listens on the loopback address.}
        error {
            set a [socket -server x -myaddr 127.0.0.1 0]
            set port [lindex [fconfigure $a -sockname] 2]
            catch {socket -server x -myaddr 127.0.0.1 $port} m o
            close $a
            return -options $o $m
        } {couldn't open socket: address already in use} {POSIX EADDRINUSE {address already in use}}
        error {socket -server x -myaddr 10.9.9.9 0} {couldn't open socket: the network policy does not allow the address "10.9.9.9"} {ZTCL NET DENIED}
        error {socket -server x -async 0} {cannot set -async option for server sockets} NONE
        error {socket -server} {no argument given for -server option} NONE
    }
    option -myaddr {
        value ADDR
        type {host name or address}
        summary {The local address of the socket.}
        description {For a client, the local address that the connection comes from. For a server, the address that it listens on. The network policy checks it.}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set s [socket -myaddr 127.0.0.1 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            set a [lindex [fconfigure $s -sockname] 0]
            close $s; close $srv
            set a
        } 127.0.0.1
        error {socket -server x -myaddr 10.9.9.9 0} {couldn't open socket: the network policy does not allow the address "10.9.9.9"} {ZTCL NET DENIED}
    }
    option -myport {
        value PORT
        type integer
        default 0
        summary {The local port of a client socket.}
        description {The port that the connection comes from. With 0, the default, the system chooses a free port.}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set s [socket -myport 0 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            set p [lindex [fconfigure $s -sockname] 2]
            close $s; close $srv
            expr {$p > 0}
        } 1
        error {socket -myport abc 127.0.0.1 1} {expected integer but got "abc"} NONE
        error {socket -server x -myport 5 0} {option -myport is not valid for servers} NONE
    }
    option -async {
        type flag
        summary {Connects in the background, and returns at once.}
        description {`socket` gives the channel before the connection is made. The channel is writable in the event loop when the connection is made or fails: then `fconfigure CHAN -error` gives an empty string or the message of the error.}
        example {
            set srv [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set s [socket -async 127.0.0.1 [lindex [fconfigure $srv -sockname] 2]]
            fileevent $s writable {set ::ok 1}
            vwait ok
            set e [fconfigure $s -error]
            close $s; close $srv
            set e
        } {}
        error {socket -server x -async 0} {cannot set -async option for server sockets} NONE
    }
}
