# The command reference: udp_conf. The format is in
# docs/dev/reference-format.md.

command udp_conf {
    area ztcl
    since 1.0.0-beta.19
    capability socket
    flags {--allow channels,event,socket,package}
    synopsis {udp_conf CHAN HOST PORT}
    synopsis {udp_conf CHAN OPTION ?VALUE OPTION VALUE ...?}
    summary {Sets the address of the sends of a UDP socket, or gives or sets its options, as `udp_conf` of tcludp.}
    description {
        `package require udp` gives the command. With HOST and PORT it sets `-remote`. With one option it gives the option, as `fconfigure` does. With pairs of an option and a value it sets them, and after `-mcastadd` or `-mcastdrop` it gives the joined groups. The options are those of a UDP channel of `ztcl::socket`.
    }
    returns {The value of an option, the joined groups after `-mcastadd` or `-mcastdrop`, or an empty string.}
    page modules/socket/
    see {udp_open ztcl::socket fconfigure}
    ztcl 1.0.0-beta.19
    example {
        package require udp
        set a [udp_open]
        set b [udp_open]
        fconfigure $a -buffering none
        udp_conf $a 127.0.0.1 [udp_conf $b -myport]
        puts -nonewline $a hi
        set got [read $b 2]
        close $a; close $b
        set got
    } {hi}
    error {package require udp; udp_conf [udp_open] -mcastadd 239.255.0.7} {couldn't set -mcastadd: the network policy does not allow the group "239.255.0.7"} {ZTCL NET DENIED}
}
