# The command reference: ztcl::tls. The format is in
# docs/dev/reference-format.md.

command ztcl::tls {
    area ztcl
    since 1.0.0-beta.1
    capability socket
    flags {--allow socket,channels,thread,event}
    setup {
        package require ztcl::tls
        # A plain TCP server on 127.0.0.1, on a port of the system, in a thread:
        # it reads 5 bytes of the ClientHello and sends the bytes of ::reply.
        set srv [thread::create {
            proc serve {c a p} {
                fconfigure $c -translation binary
                read $c 5
                puts -nonewline $c $::reply; flush $c
                after 500; close $c
            }
            set ::reply ""
            set ::port [lindex [fconfigure [socket -server serve -myaddr 127.0.0.1 0] -sockname] 2]
            thread::wait
        }]
        set port [thread::send $srv {set ::port}]
    }
    synopsis {ztcl::tls socket ?-async? ?-servername NAME? ?-alpn PROTOCOLS? ?-cadata PEM? ?-verify BOOLEAN? ?-timeout MS? HOST PORT}
    summary {Opens a TLS 1.3 connection to a server and gives a channel.}
    description {
        A TLS 1.3 client. `ztcl::tls socket` connects to a server, runs the handshake, checks the certificate chain and the host name, and gives a channel that the script reads and writes with `gets`, `read`, `puts`, and `close`, as a channel of `socket`. The record layer, the handshake, the X.509 checks, and the trust stores are Zig code in the program.

        Load the module with `package require ztcl::tls`. It needs the capabilities `socket` and `channels`, and the network policy of the embedder applies as it does to `socket`: the default policy allows loopback addresses only, so a server on the internet also needs `--net any` or a rule for the host. The command is also `ztcl::tls::socket`. WebAssembly builds do not have the module.

        This version has the client only. A read of a TLS channel with `-blocking 0` gives the bytes that are ready and does not wait. A write does not wait either: the channel keeps the bytes that the peer has no room for, and the event loop sends them. A TLS channel cannot move to another thread with `thread::transfer`. The client sends no certificate, and there is no session resumption and no 0-RTT data.

        The examples of this page run with `--allow socket,channels,thread,event`. The setup starts a plain TCP server on 127.0.0.1 in a thread, so each example gets a fixed reply of a server with no handshake of its own.
    }
    returns {The name of the channel, such as `sock3`.}
    page modules/tls/
    names {ztcl::tls::socket ztcl::tls::import ztcl::tls::status}
    see {socket chan fconfigure}
    example {
        thread::send $srv [list set ::reply [binary decode hex 15030300020228]]
        catch {ztcl::tls socket 127.0.0.1 $port} msg opts
        list $msg [dict get $opts -errorcode]
    } {{TLS error: the server sent the alert handshake_failure (40)} {ZTCL TLS ALERT handshake_failure}}
    error {ztcl::tls bogus} {unknown or ambiguous subcommand "bogus": must be import, socket, or status} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::tls} {wrong # args: should be "ztcl::tls subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand socket {
        synopsis {ztcl::tls socket ?-async? ?-servername NAME? ?-alpn PROTOCOLS? ?-cadata PEM? ?-verify BOOLEAN? ?-timeout MS? HOST PORT}
        summary {Opens the connection and gives the name of the channel.}
        description {
            Connects to HOST on PORT with TCP and runs the handshake before it returns. A failed handshake closes the connection and gives an error. The client offers the hybrid post-quantum group X25519MLKEM768 first, then X25519, P-384, and P-256 last, for the key exchange. It sends a key share for X25519MLKEM768 and one for X25519, so a server with no post-quantum group needs no HelloRetryRequest. P-256 is for compatibility only ([ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171)). The client offers the suites AES-128-GCM, AES-256-GCM, and ChaCha20-Poly1305. It checks the chain of the server with the rules of RFC 5280, the host name with the rules of RFC 6125, and the dates against the clock of the host. The trust anchors come from the store of the system, which loads once for each process: the CA bundle file of the distribution on Linux, the keychain on macOS, and the ROOT store on Windows.

            A server that closes the TCP connection with no `close_notify` alert gives the end of the data, and `eof` gives 1. Many HTTP servers close in this way.

            The errors of the handshake: `ZTCL TLS CERTIFICATE REASON` when the chain or the host name does not pass the checks, with a REASON such as `UnknownIssuer`, `HostName`, or `Expired`; `ZTCL TLS ALERT NAME` when the server sends a fatal alert; and `ZTCL NET DENIED` when the network policy does not allow the host. Wrong data of the server gives `ZTCL TLS ERROR ALERT` with the alert that the client sent, such as `unexpected_message` for data that is no TLS, and a close of the server in the handshake gives `ZTCL TLS EOF`. The errors of the options have `-errorcode NONE`.
        }
        returns {The name of the channel.}
        see {socket close}
        argument HOST {
            type {host name or address}
            summary {The server.}
        }
        argument PORT {
            type integer
            summary {The TCP port of the server.}
        }
        example {
            thread::send $srv [list set ::reply [binary decode hex 15030300020230]]
            catch {ztcl::tls::socket 127.0.0.1 $port} msg opts
            list $msg [dict get $opts -errorcode]
        } {{TLS error: the server sent the alert unknown_ca (48)} {ZTCL TLS ALERT unknown_ca}}
        example {
            thread::send $srv [list set ::reply ""]
            catch {ztcl::tls socket 127.0.0.1 $port} msg opts
            list $msg [dict get $opts -errorcode]
        } {{TLS error: the server closed the connection in the handshake} {ZTCL TLS EOF}}
        example {
            thread::send $srv [list set ::reply [string repeat "HTTP/1.0 400 Bad\r\n" 20]]
            catch {ztcl::tls socket 127.0.0.1 $port} msg opts
            list $msg [dict get $opts -errorcode]
        } {{TLS error: UnexpectedMessage (alert unexpected_message)} {ZTCL TLS ERROR unexpected_message}}
        error {
            set s [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
            set free [lindex [fconfigure $s -sockname] 2]
            close $s
            ztcl::tls socket 127.0.0.1 $free
        } {couldn't open socket: connection refused} {POSIX ECONNREFUSED {connection refused}}
        error {ztcl::tls socket 127.0.0.1 x} {expected integer but got "x"} NONE
        error {ztcl::tls socket 127.0.0.1 99999} {couldn't open socket: port number too high} NONE
        error {ztcl::tls socket 127.0.0.1} {wrong # args: should be "ztcl::tls socket ?-async? ?-servername name? ?-alpn protocols? ?-cadata pem? ?-verify boolean? ?-timeout ms? host port"} {TCL WRONGARGS}
        option -async {
            type flag
            summary {Has no effect.}
            description {The handshake ends before the command returns, so the command always waits. It takes the flag because `http::geturl` gives it to the command of `http::register` for a request with `-timeout`.}
            example {
                thread::send $srv [list set ::reply [binary decode hex 15030300020228]]
                catch {ztcl::tls socket -async 127.0.0.1 $port} msg
                set msg
            } {TLS error: the server sent the alert handshake_failure (40)}
        }
        error {ztcl::tls socket -bogus 1 127.0.0.1 1} {bad option "-bogus": must be -alpn, -cadata, -servername, -timeout, or -verify} NONE
        option -servername {
            value NAME
            type {DNS name}
            default HOST
            summary {Gives the DNS name for SNI and for the check of the certificate.}
            description {The name that the client sends in SNI and checks in the certificate. It serves a HOST that is an address.}
            example {
                thread::send $srv [list set ::reply [binary decode hex 15030300020228]]
                catch {ztcl::tls socket -servername a.example 127.0.0.1 $port} msg
                set msg
            } {TLS error: the server sent the alert handshake_failure (40)}
            error {ztcl::tls socket -servername} {wrong # args: should be "ztcl::tls socket ?-async? ?-servername name? ?-alpn protocols? ?-cadata pem? ?-verify boolean? ?-timeout ms? host port"} {TCL WRONGARGS}
        }
        option -alpn {
            value PROTOCOLS
            type list
            summary {Gives a list of up to 8 ALPN protocols.}
            description {The ALPN protocols that the client offers, such as `{h2 http/1.1}`.}
            example {
                thread::send $srv [list set ::reply [binary decode hex 15030300020228]]
                catch {ztcl::tls socket -alpn {h2 http/1.1} 127.0.0.1 $port} msg
                set msg
            } {TLS error: the server sent the alert handshake_failure (40)}
            error {ztcl::tls socket -alpn {a b c d e f g h i} 127.0.0.1 1} {-alpn has more than 8 protocols} NONE
        }
        option -cadata {
            value PEM
            type {PEM text}
            default {the store of the system}
            summary {Gives the trust anchors as PEM text.}
            description {The trust anchors of the check of the chain, as the PEM text of one or more certificates. The store of the system is not used then.}
            example {
                catch {ztcl::tls socket -cadata junk 127.0.0.1 $port} msg
                set msg
            } {-cadata has no certificate}
            error {ztcl::tls socket -cadata junk 127.0.0.1 1} {-cadata has no certificate} NONE
        }
        option -verify {
            value BOOLEAN
            type boolean
            default 1
            summary {Turns the checks of the chain and of the host name on or off.}
            description {With 0, the chain and the host name are not checked, for tests only. The signature of the handshake is always checked.}
            example {
                thread::send $srv [list set ::reply [binary decode hex 15030300020228]]
                catch {ztcl::tls socket -verify 0 127.0.0.1 $port} msg
                set msg
            } {TLS error: the server sent the alert handshake_failure (40)}
            error {ztcl::tls socket -verify x 127.0.0.1 1} {expected boolean value but got "x"} {TCL VALUE NUMBER}
        }
        option -timeout {
            value MS
            type integer
            default 0
            summary {Limits the connection and the handshake to MS milliseconds.}
            description {The name lookup, the TCP connection, and the handshake have MS ms together. When the time ends first, the command stops with the error `ZTCL TLS TIMEOUT` and closes the connection. 0 is no limit. After the handshake, reads and writes have no limit of this option: a non-blocking channel and `fileevent` limit them.}
            example {
                thread::send $srv [list set ::reply ""]
                catch {ztcl::tls socket -verify 0 -timeout 100 127.0.0.1 $port} msg opts
                list $msg [dict get $opts -errorcode]
            } {{TLS handshake timed out after 100 ms} {ZTCL TLS TIMEOUT}}
            error {ztcl::tls socket -timeout -1 127.0.0.1 1} {bad -timeout "-1": must be 0 or more ms} NONE
        }
    }

    subcommand import {
        synopsis {ztcl::tls import CHANNEL ?-servername NAME? ?-alpn PROTOCOLS? ?-cadata PEM? ?-verify BOOLEAN? ?-timeout MS?}
        summary {Starts TLS on a socket that is open already, as STARTTLS does.}
        description {
            Runs the handshake on the connected socket CHANNEL, and from then on each read and write of the channel goes through TLS. SMTP and XMPP start in plain text and switch with a command such as STARTTLS; the script sends that command, reads the answer of the server, and then calls `ztcl::tls import`.

            The channel must block, and its read buffer must be empty: the handshake reads the socket itself, so bytes of the server that the channel read already would be lost. The output that waits goes out first. A failed handshake leaves the channel open, and the script closes it.

            The channel does not keep the name of its host, so `-servername` is needed for the check of the certificate, or `-verify 0`. The options and the errors of the handshake are those of `ztcl::tls socket`.
        }
        returns {The name of the channel.}
        see {socket}
        example {
            thread::send $srv [list set ::reply [binary decode hex 15030300020228]]
            set c [socket 127.0.0.1 $port]
            catch {ztcl::tls import $c -servername a.example} msg
            close $c
            set msg
        } {TLS error: the server sent the alert handshake_failure (40)} -note {A plain socket, then the handshake on it. The server of this page answers with an alert, so the handshake fails, and the script closes the channel.}
        example {
            thread::send $srv [list set ::reply ""]
            set c [socket 127.0.0.1 $port]
            catch {ztcl::tls import $c -verify 0 -timeout 100} msg opts
            close $c
            list $msg [dict get $opts -errorcode]
        } {{TLS handshake timed out after 100 ms} {ZTCL TLS TIMEOUT}} -note {A STARTTLS client limits the handshake as it limits each read: the server of this page does not answer, so the import stops after 100 ms. The channel stays open, and the script closes it.}
        error {ztcl::tls import nosuch -verify 0} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
        error {ztcl::tls import} {wrong # args: should be "ztcl::tls import channel ?-servername name? ?-alpn protocols? ?-cadata pem? ?-verify boolean? ?-timeout ms?"} {TCL WRONGARGS}
        option -servername {
            type {string}
            summary {Gives the DNS name for SNI and for the check of the certificate.}
        }
        option -alpn {
            type {list of names}
            summary {Gives a list of up to 8 ALPN protocols.}
        }
        option -cadata {
            type {string}
            summary {Gives the trust anchors as PEM text.}
        }
        option -verify {
            type {boolean}
            summary {Turns the checks of the chain and of the host name on or off.}
        }
        option -timeout {
            type {integer}
            summary {Limits the handshake to a number of milliseconds.}
        }
    }

    subcommand status {
        synopsis {ztcl::tls status CHANNEL}
        summary {Gives the protocol, the suite, and the certificate of the server of a TLS channel.}
        description {
            Gives a dict with the keys of `tls::status` of tcltls: `version` (`TLSv1.3`), `cipher` (such as `TLS_AES_128_GCM_SHA256`), `sbits` (the bits of the key of the suite), and `alpn` (the protocol of ALPN, or an empty string). For the certificate of the server it adds `subject` and `issuer` in the form of RFC 2253 (`CN=example.com,O=Example`), `notBefore` and `notAfter` in the form of OpenSSL (`Nov 27 07:24:16 2026 GMT`), `serialNumber` in hexadecimal, `sha1_hash` and `sha256_hash` of the DER, and `certificate` as PEM text.
        }
        returns {A dict.}
        example {
            set c [socket 127.0.0.1 $port]
            catch {ztcl::tls status $c} msg opts
            close $c
            list [string map [list $c CHAN] $msg] [dict get $opts -errorcode]
        } {{channel "CHAN" is not a TLS channel} {ZTCL TLS STATUS}} -note {A plain socket has no status of TLS. On a channel of `ztcl::tls socket`, the dict has the keys above, such as `version TLSv1.3`.}
        error {ztcl::tls status nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL}
        error {ztcl::tls status stdout} {channel "stdout" is not a TLS channel} {ZTCL TLS STATUS}
    }
}
