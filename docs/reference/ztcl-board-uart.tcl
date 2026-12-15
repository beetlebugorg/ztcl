# The command reference: ztcl::board::uart. The format is in
# docs/dev/reference-format.md.

command ztcl::board::uart {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::uart SUBCOMMAND ?BYTE?}
    summary {Reads and writes bytes on the serial port, UART0.}
    description {`puts` writes to the same port. On the fake board, `ztcl::avr::fake input TEXT` queues the bytes that `read` gives.}
    page modules/avr/
    example {ztcl::avr::fake input A; ztcl::board::uart read} 65
    error {ztcl::board::uart nope} {usage: ztcl::board::uart read|write ...} NONE
    subcommand read {
        synopsis {ztcl::board::uart read}
        summary {Gives the next byte that came.}
        description {It does not wait. It gives -1 when no byte has come.}
        returns {The byte, 0 to 255, or -1.}
        example {ztcl::avr::fake input Hi; ztcl::board::uart read; ztcl::board::uart read} 105
        example {ztcl::avr::fake reset; ztcl::board::uart read} -1
        noerrors {Each call gives a byte or -1.}
    }
    subcommand write {
        synopsis {ztcl::board::uart write BYTE}
        summary {Sends a byte.}
        description {Only the low 8 bits of BYTE count.}
        returns {An empty string.}
        example {ztcl::board::uart write 72; ztcl::board::uart write 105} {} -output Hi
        noerrors {Any integer is a byte: its low 8 bits count.}
    }
}
