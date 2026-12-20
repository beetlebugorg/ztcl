# The command reference: ztcl::socket::entropy. The format is in
# docs/dev/reference-format.md.

command ztcl::socket::entropy {
    area ztcl
    since 1.0.0-beta.26
    capability socket
    flags {--allow socket}
    synopsis {ztcl::socket::entropy COUNT}
    summary {Gives COUNT random bytes from the entropy of the system.}
    description {
        `ztcl::socket::entropy` reads COUNT bytes from the random source of the system, as a byte array. The package `ztcl::websocket` uses it for the key of the handshake and the masks of the frames, which RFC 6455 requires to be unpredictable. It needs the capability `socket`, the capability of each command that sends these bytes.

        COUNT is from 0 to 4096.
    }
    returns {A byte array of COUNT bytes.}
    page modules/websocket/
    see {ztcl::websocket}
    ztcl 1.0.0-beta.26
    argument COUNT {
        type {integer, 0 to 4096}
        summary {The number of bytes.}
    }
    example {
        string length [ztcl::socket::entropy 16]
    } {16}
    example {
        expr {[ztcl::socket::entropy 16] ne [ztcl::socket::entropy 16]}
    } {1} -note {Two calls give different bytes.}
    error {ztcl::socket::entropy 5000} {bad count "5000": must be from 0 to 4096} {ZTCL SOCKET ENTROPY}
    error {ztcl::socket::entropy} {wrong # args: should be "ztcl::socket::entropy count"} {TCL WRONGARGS}
}
