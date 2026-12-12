# The command reference: ztcl::socket. The format is in
# docs/dev/reference-format.md.

command ztcl::socket {
    area ztcl
    since 1.0.0-beta.19
    capability socket
    flags {--allow channels,event,socket}
    synopsis {ztcl::socket udp ?-family inet|inet6? ?-myaddr ADDR? ?-myport PORT? ?-reuseaddr BOOLEAN? ?HOST PORT?}
    summary {Opens a socket of a type other than TCP, such as UDP, and gives its channel.}
    description {
        `ztcl::socket` opens the socket types that `socket` of Tcl does not have, and keeps `socket` as it is for TCP. This release has the type `udp`. The page of the module has the plan of the other types.

        A UDP channel moves datagrams. One read of the system takes one datagram, and `fconfigure CHAN -peer` gives the address and the port of its sender. One `flush` sends the output buffer as one datagram, to the address of `-remote`. With HOST and PORT the socket is connected: it sends to HOST and PORT, and the system drops each datagram from another address. The channel options of UDP have the names of the `udp` package of Tcl (tcludp): `-remote`, `-peer`, `-myport`, `-broadcast`, `-ttl`, `-mcastadd`, `-mcastdrop`, `-mcastgroups`, `-mcastloop`, and `-mcastif`, and ztcl adds `-family` and `-dropped`. `package require udp` gives `udp_open` and `udp_conf`.

        The network policy of `socket` holds for each datagram: the local address, HOST, each address of `-remote`, and the sender of each datagram that the channel reads. A read drops a datagram from an address that the policy refuses, and `-dropped` counts it. A join of a multicast group needs a group that the policy allows by address, so the default policy (`loopback`) allows none. With no `-myaddr`, the socket binds the loopback address under the `loopback` policy, and each address under another policy.

        An interpreter has at most 64 UDP sockets, a socket joins at most 20 groups, and a datagram that a script sends has at most 65,507 bytes.
    }
    returns {The name of the channel, such as `sock3`.}
    page modules/socket/
    see {socket fconfigure fileevent}
    ztcl 1.0.0-beta.19
    argument HOST {
        type {host name or address}
        summary {The address that the socket sends to; the system drops each datagram from another address.}
    }
    argument PORT {
        type {integer, 0 to 65535}
        summary {The UDP port of HOST.}
    }
    example {
        set a [ztcl::socket udp]
        set b [ztcl::socket udp 127.0.0.1 [fconfigure $a -myport]]
        fconfigure $b -buffering none
        puts -nonewline $b hello
        set got [read $a 5]
        close $a; close $b
        set got
    } {hello}
    example {
        set a [ztcl::socket udp]
        set b [ztcl::socket udp]
        fconfigure $a -remote [list 127.0.0.1 [fconfigure $b -myport]]
        puts -nonewline $a ping; flush $a
        set got [read $b 4]
        set from [expr {[fconfigure $b -peer] eq [list 127.0.0.1 [fconfigure $a -myport]]}]
        close $a; close $b
        list $got $from
    } {ping 1} -note {`-remote` sets the address of each send, and `-peer` gives the sender of the last datagram.}
    example {
        set s [ztcl::socket udp]
        puts $s x
        catch {flush $s} msg
        close $s
        string map [list $s CHAN] $msg
    } {error flushing "CHAN": destination address required} -note {A socket with no HOST and no `-remote` has no address to send to: the error code is `POSIX EDESTADDRREQ`.}
    error {ztcl::socket tcp} {bad type "tcp": must be udp} {TCL LOOKUP INDEX type tcp}
    error {ztcl::socket udp 10.1.2.3 53} {couldn't open socket: the network policy does not allow the host "10.1.2.3"} {ZTCL NET DENIED}
    error {ztcl::socket udp 127.0.0.1} {wrong # args: should be "ztcl::socket udp ?-family inet|inet6? ?-myaddr addr? ?-myport port? ?-reuseaddr boolean? ?host port?"} {TCL WRONGARGS}
    error {ztcl::socket udp -bogus 1} {bad option "-bogus": must be -family, -myaddr, -myport, or -reuseaddr} {TCL LOOKUP INDEX option}

    option -family {
        value FAMILY
        type string
        values {inet inet6}
        summary {The family of the socket: IPv4 or IPv6.}
        description {With no `-family`, HOST or `-myaddr` sets the family, and `inet` is the default.}
        example {
            set s [ztcl::socket udp -family inet]
            set f [fconfigure $s -family]
            close $s
            set f
        } {inet}
        error {ztcl::socket udp -family ip} {bad family "ip": must be inet or inet6} {TCL LOOKUP INDEX family}
    }
    option -myaddr {
        value ADDR
        type {host name or address}
        summary {The local address to bind.}
        description {The address goes through the network policy. The any address (`0.0.0.0` or `::`) needs a policy other than `loopback`.}
        example {
            set s [ztcl::socket udp -myaddr 127.0.0.1]
            set p [string is integer -strict [fconfigure $s -myport]]
            close $s
            set p
        } {1}
        error {ztcl::socket udp -myaddr 0.0.0.0} {couldn't open socket: the network policy does not allow the address "0.0.0.0"} {ZTCL NET DENIED}
    }
    option -myport {
        value PORT
        type {integer, 0 to 65535}
        default 0
        summary {The local port; 0 asks the system for a free port.}
        description {`fconfigure CHAN -myport` gives the port that the system gave.}
        example {
            set s [ztcl::socket udp -myport 0]
            set p [expr {[fconfigure $s -myport] > 0}]
            close $s
            set p
        } {1}
        error {ztcl::socket udp -myport 99999} {couldn't open socket: port number too high} NONE
    }
    option -reuseaddr {
        value BOOLEAN
        type boolean
        default 0
        summary {Lets more sockets bind the same port, as a multicast receiver needs.}
        description {It sets SO_REUSEADDR, and SO_REUSEPORT on macOS.}
        example {
            set a [ztcl::socket udp -reuseaddr 1]
            set b [ztcl::socket udp -reuseaddr 1 -myport [fconfigure $a -myport]]
            set same [expr {[fconfigure $a -myport] == [fconfigure $b -myport]}]
            close $a; close $b
            set same
        } {1}
        error {ztcl::socket udp -reuseaddr maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
    }
}
