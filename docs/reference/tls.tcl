# The command reference: tls. The format is in
# docs/dev/reference-format.md.

command tls {
    area system
    since 1.0.0-beta.10
    capability package
    flags {--allow package,socket,channels,thread,event,file}
    setup {
        package require tls
        # A plain TCP server on 127.0.0.1, on a port of the system, in a
        # thread: it reads 5 bytes of the ClientHello and answers with the
        # alert handshake_failure, so the examples need no network.
        set srv [thread::create {
            proc serve {c a p} {
                fconfigure $c -translation binary
                read $c 5
                puts -nonewline $c [binary decode hex 15030300020228]; flush $c
                after 500; close $c
            }
            set ::port [lindex [fconfigure [socket -server serve -myaddr 127.0.0.1 0] -sockname] 2]
            thread::wait
        }]
        set port [thread::send $srv {set ::port}]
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
        example {
            catch {tls::socket -servername a.example 127.0.0.1 $port} msg opts
            list $msg [dict get $opts -errorcode]
        } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}} -note {The server of this page answers the handshake with an alert. A server of the network gives a channel for `gets` and `puts`.}
        error {tls::socket -tls1 1 127.0.0.1 1} {tls::socket: -tls1 is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}
        error {tls::socket -cipher AES128-SHA 127.0.0.1 1} {tls::socket: -cipher is not supported by ztcl::tls} {TLS UNSUPPORTED}
        error {tls::socket -bogus 1 127.0.0.1 1} {tls::socket: bad option "-bogus"} {TLS OPTION}

        option -servername {
            value NAME
            type {string}
            summary {Sets the server name that the client sends in the handshake.}
            description {The name goes in the extension SNI. It is also the name that the certificate must match.}
            example {
                catch {tls::socket -servername a.example 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
            noerrors {Each name is valid.}
        }

        option -alpn {
            value PROTOCOLS
            type {list of names}
            summary {Sets the protocols that the client offers with ALPN.}
            description {The server picks one of them. `tls::status` gives the one that it picks.}
            example {
                catch {tls::socket -alpn {h2 http/1.1} 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
            noerrors {Each list is valid.}
        }

        option -cafile {
            value FILE
            type {path}
            summary {Reads the trusted certificates from a file.}
            description {The file has certificates in PEM form. It needs the capability `file`.}
            example {
                catch {tls::socket -cafile ca.pem 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{couldn't open "ca.pem": no such file or directory} {POSIX ENOENT {no such file or directory}}}
            noerrors {A file that is missing is an error before the connection.}
        }

        option -cadir {
            value DIR
            type {path}
            summary {Reads the trusted certificates from a folder.}
            description {The folder has certificates in PEM form. It needs the capability `file`.}
            example {
                catch {tls::socket -cadir cadir 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
            noerrors {A folder with no certificate is no error before the handshake.}
        }

        option -request {
            value BOOLEAN
            type {boolean}
            default {1}
            summary {Says if the client asks for the certificate of the server.}
            description {A value of 0 gives `-verify 0` to `ztcl::tls socket`: the client does not check the certificate.}
            example {
                catch {tls::socket -request 0 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
            noerrors {Each boolean is valid.}
        }

        option -require {
            value BOOLEAN
            type {boolean}
            default {1}
            summary {Says if the certificate of the server must pass the check.}
            description {A value of 0 gives `-verify 0` to `ztcl::tls socket`: the client does not check the certificate.}
            example {
                catch {tls::socket -require 0 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
            noerrors {Each boolean is valid.}
        }

        option -async {
            type {flag}
            summary {Asks for a connection that does not wait.}
            description {The handshake runs before the command returns, so the option has no effect.}
            example {
                catch {tls::socket -async 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand import {
        synopsis {tls::import CHANNEL ?OPTIONS?}
        summary {Starts TLS on a connected socket, as STARTTLS does.}
        description {
            Runs `ztcl::tls import` on CHANNEL with the options of `tls::socket`. The channel must block and have no read data that waits. Give `-servername`, the name to check, or `-require 0`.
        }
        returns {The name of the channel.}
        example {
            set c [socket 127.0.0.1 $port]
            catch {tls::import $c -servername a.example} msg
            close $c
            set msg
        } {TLS error: the server sent the alert handshake_failure (40)} -note {The server of this page answers each handshake with an alert, so the import fails, and the script closes the channel.}
        error {tls::import nosuch -require 0} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand status {
        synopsis {tls::status ?-local? CHANNEL}
        summary {Gives the session and the certificate of the server.}
        description {
            Gives the dict of `ztcl::tls status`: `version`, `cipher`, `sbits`, `alpn`, and for the certificate of the server `subject`, `issuer`, `notBefore`, `notAfter`, `serialNumber`, `sha1_hash`, `sha256_hash`, and `certificate`. The client has no certificate, so `-local` gives the keys of the session only.
        }
        returns {A dict.}
        example {
            set c [socket 127.0.0.1 $port]
            catch {tls::status $c} msg opts
            close $c
            dict get $opts -errorcode
        } {ZTCL TLS STATUS} -note {A plain socket has no status of TLS.}
        error {tls::status nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
        option -local {
            type {flag}
            summary {Gives the keys of the session only, with no certificate.}
        }
    }

    subcommand handshake {
        synopsis {tls::handshake CHANNEL}
        summary {Gives 1: the handshake is done when the channel exists.}
        description {`tls::socket` and `tls::import` run the whole handshake before they return, so a TLS channel has always finished it. A channel that is not TLS is an error.}
        returns {1.}
        example {
            set c [socket 127.0.0.1 $port]
            catch {tls::handshake $c} msg opts
            close $c
            dict get $opts -errorcode
        } {ZTCL TLS STATUS} -note {A plain socket has no handshake.}
        error {tls::handshake nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand connection {
        synopsis {tls::connection CHANNEL}
        summary {Gives the protocol, the cipher, the protocol of ALPN, and the bits of the key.}
        description {Gives the keys of the session of `tls::status`, under the names of tcltls: `protocol` (`TLSv1.3`), `cipher`, `alpn`, and `sbits`. A channel that is not TLS is an error.}
        returns {A dict with the keys protocol, cipher, alpn, and sbits.}
        example {
            set c [socket 127.0.0.1 $port]
            catch {tls::connection $c} msg opts
            close $c
            dict get $opts -errorcode
        } {ZTCL TLS STATUS}
        error {tls::connection nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
    }

    subcommand ciphers {
        synopsis {tls::ciphers ?PROTOCOL? ?VERBOSE? ?SUPPORTED?}
        summary {Gives the suites of TLS 1.3.}
        description {Gives the names of the cipher suites of TLS 1.3 that the client offers, in the form of the RFC. PROTOCOL may be `tls1.3`; another protocol is an error, as ztcl::tls has no other. VERBOSE and SUPPORTED change nothing.}
        returns {A list of the names of the suites.}
        example {tls::ciphers} {TLS_AES_128_GCM_SHA256 TLS_AES_256_GCM_SHA384 TLS_CHACHA20_POLY1305_SHA256}
        error {tls::ciphers tls1.2} {tls::ciphers: protocol "tls1.2" is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}
    }

    subcommand protocols {
        synopsis {tls::protocols}
        summary {Gives the protocols of the client.}
        description {Gives the list of the protocols that `tls::socket` can use. ztcl::tls has TLS 1.3 only.}
        returns {`tls1.3`.}
        example {tls::protocols} tls1.3
        error {tls::protocols x} {wrong # args: should be "tls::protocols"} {TCL WRONGARGS}
    }

    subcommand version {
        synopsis {tls::version}
        summary {Gives the name of the TLS code.}
        description {Gives the name of the TLS code in place of the version of OpenSSL that tcltls gives, so a script can tell the two apart.}
        returns {`ztcl::tls TLS 1.3`.}
        example {tls::version} {ztcl::tls TLS 1.3}
        error {tls::version x} {wrong # args: should be "tls::version"} {TCL WRONGARGS}
    }

    subcommand init {
        synopsis {tls::init ?OPTIONS?}
        summary {Sets the default options of the next tls::socket and tls::import.}
        description {The options of a later call come after these, so they win. An option that ztcl::tls cannot keep is an error here too.}
        returns {An empty string.}
        example {tls::init -servername example.com} {}
        error {tls::init -ssl3 1} {tls::init: -ssl3 is not supported: ztcl::tls has TLS 1.3 only} {TLS UNSUPPORTED}
    }

    subcommand unimport {
        synopsis {tls::unimport CHANNEL}
        summary {Not supported: a TLS channel stays TLS until it closes.}
        description {tcltls removes the TLS layer of a channel with this command. ztcl::tls cannot give the plain socket back, so the command is always an error with `-errorcode {TLS UNSUPPORTED}`, and the channel stays as it was.}
        returns {Nothing: the command is always an error.}
        example {
            catch {tls::unimport sock1} msg opts
            dict get $opts -errorcode
        } {TLS UNSUPPORTED}
        error {tls::unimport sock1} {tls::unimport is not supported by ztcl::tls} {TLS UNSUPPORTED}
    }
}
