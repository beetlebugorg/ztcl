# The command reference: udp_open. The format is in
# docs/dev/reference-format.md.

command udp_open {
    area ztcl
    since 1.0.0-beta.19
    capability socket
    flags {--allow channels,event,socket,package}
    synopsis {udp_open ?PORT? ?reuse? ?ipv6?}
    summary {Opens a UDP socket, as `udp_open` of the `udp` package of Tcl (tcludp).}
    description {
        `package require udp` gives the command. It opens `ztcl::socket udp -myport PORT`: the word `reuse` adds `-reuseaddr 1`, and the word `ipv6` adds `-family inet6`. The channel has the options of a UDP channel of `ztcl::socket`, and `udp_conf` sets them.
    }
    returns {The name of the channel.}
    page modules/socket/
    see {udp_conf ztcl::socket}
    ztcl 1.0.0-beta.19
    argument PORT {
        type {integer, 0 to 65535}
        default 0
        summary {The local port; 0 asks the system for a free port.}
    }
    example {
        package require udp
        set s [udp_open]
        set p [expr {[udp_conf $s -myport] > 0}]
        close $s
        set p
    } {1}
    error {package require udp; udp_open x} {wrong # args: should be "udp_open ?localport? ?reuse? ?ipv6?"} NONE
}
