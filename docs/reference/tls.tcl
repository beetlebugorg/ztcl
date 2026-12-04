# The command reference: tls. The format is in
# docs/dev/reference-format.md.

command tls {
    area system
    since 1.0.0-beta.10
    capability package
    flags {--allow package,socket,channels}
    setup {
        package require tls
    }
    synopsis {tls::socket ?OPTIONS? HOST PORT}
    summary {The commands of the C extension tcltls, over the TLS 1.3 client of ztcl::tls.}
    description {
        `package require tls` gives the commands of tcltls 1.7 for scripts that use it, such as `tls::socket`, `tls::import`, and `http::register https 443 ::tls::socket`. The package is a Tcl script in the program over the module `ztcl::tls`: the TLS code is Zig code of ztcl, and no OpenSSL is loaded.

        It needs the capabilities `package`, `socket`, and `channels`, and the network policy of the embedder applies as it does to `socket`.

        The client has TLS 1.3 only, and it checks the chain and the host name of the server by default, with the store of the system. tcltls checks them only with `-require 1`; here `-require 0` or `-request 0` turns the check off. An option that ztcl::tls cannot keep is an error, so a script never gets less than it asked for: `-ssl2`, `-ssl3`, `-tls1`, and `-tls1.1` with a true value, `-tls1.3 0`, `-cipher`, `-ciphersuites`, the client certificate (`-certfile`, `-keyfile`, `-password`), `-server`, `-myaddr`, `-myport`, `-command`, and `-validatecommand`. These errors have `-errorcode {TLS UNSUPPORTED}`. `-autoservername` and `-tls1.2` are accepted: the client always sends the name of the host, and the server picks TLS 1.3.
    }
    returns {The result of the command.}
    page modules/tls/
    names {tls::socket tls::import tls::status tls::handshake tls::connection tls::ciphers tls::protocols tls::version tls::init tls::unimport}
    see {ztcl::tls http socket}
    difference {tcltls checks the certificate of the server only with `-require 1`. This package checks it by default.}
    example {package require tls} 1.7.22
    example {tls::protocols} tls1.3
    error {tls::socket -tls1 1 127.0.0.1 1} {tls::socket: -tls1 is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}

    subcommand socket {
        synopsis {tls::socket ?-servername NAME? ?-alpn PROTOCOLS? ?-cafile FILE? ?-cadir DIR? ?-request BOOLEAN? ?-require BOOLEAN? ?-async? HOST PORT}
        summary {Opens a TLS connection and gives the channel.}
        description {
            Runs `ztcl::tls socket` with the options of ztcl::tls: `-servername` and `-alpn` stay, `-cafile` and `-cadir` are read into `-cadata` (with the capability `file`), and `-require 0` or `-request 0` gives `-verify 0`. The handshake runs before the command returns, so `-async` has no effect.
        }
        returns {The name of the channel.}
        error {tls::socket -tls1 1 127.0.0.1 1} {tls::socket: -tls1 is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}
        error {tls::socket -cipher AES128-SHA 127.0.0.1 1} {tls::socket: -cipher is not supported by ztcl::tls} {TLS UNSUPPORTED}
        error {tls::socket -bogus 1 127.0.0.1 1} {tls::socket: bad option "-bogus"} {TLS OPTION}
    }

    subcommand import {
        synopsis {tls::import CHANNEL ?OPTIONS?}
        summary {Starts TLS on a connected socket, as STARTTLS does.}
        description {
            Runs `ztcl::tls import` on CHANNEL with the options of `tls::socket`. The channel must block and have no read data that waits. Give `-servername`, the name to check, or `-require 0`.
        }
        returns {The name of the channel.}
        error {tls::import nosuch -require 0} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand status {
        synopsis {tls::status ?-local? CHANNEL}
        summary {Gives the session and the certificate of the server.}
        description {
            Gives the dict of `ztcl::tls status`: `version`, `cipher`, `sbits`, `alpn`, and for the certificate of the server `subject`, `issuer`, `notBefore`, `notAfter`, `serialNumber`, `sha1_hash`, `sha256_hash`, and `certificate`. The client has no certificate, so `-local` gives the keys of the session only.
        }
        returns {A dict.}
        error {tls::status nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand handshake {
        synopsis {tls::handshake CHANNEL}
        summary {Gives 1: the handshake is done when the channel exists.}
        returns {1.}
        error {tls::handshake nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand connection {
        synopsis {tls::connection CHANNEL}
        summary {Gives the protocol, the cipher, the protocol of ALPN, and the bits of the key.}
        returns {A dict with the keys protocol, cipher, alpn, and sbits.}
        error {tls::connection nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand ciphers {
        synopsis {tls::ciphers ?PROTOCOL? ?VERBOSE? ?SUPPORTED?}
        summary {Gives the suites of TLS 1.3.}
        returns {A list of the names of the suites.}
        example {tls::ciphers} {TLS_AES_128_GCM_SHA256 TLS_AES_256_GCM_SHA384 TLS_CHACHA20_POLY1305_SHA256}
        error {tls::ciphers tls1.2} {tls::ciphers: protocol "tls1.2" is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}
    }

    subcommand protocols {
        synopsis {tls::protocols}
        summary {Gives the protocols of the client.}
        returns {`tls1.3`.}
        example {tls::protocols} tls1.3
        error {tls::protocols x} {wrong # args: should be "tls::protocols"} {TCL WRONGARGS}
    }

    subcommand version {
        synopsis {tls::version}
        summary {Gives the name of the TLS code.}
        returns {`ztcl::tls TLS 1.3`.}
        example {tls::version} {ztcl::tls TLS 1.3}
        error {tls::version x} {wrong # args: should be "tls::version"} {TCL WRONGARGS}
    }

    subcommand init {
        synopsis {tls::init ?OPTIONS?}
        summary {Sets the default options of the next tls::socket and tls::import.}
        description {The options of a later call come after these, so they win. An option that ztcl::tls cannot keep is an error here too.}
        returns {An empty string.}
        error {tls::init -ssl3 1} {tls::init: -ssl3 is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}
    }

    subcommand unimport {
        synopsis {tls::unimport CHANNEL}
        summary {Not supported: a TLS channel stays TLS until it closes.}
        error {tls::unimport sock1} {tls::unimport is not supported by ztcl::tls} {TLS UNSUPPORTED}
    }
}
