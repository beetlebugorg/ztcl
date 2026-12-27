# Module `ztcl::tls`

`ztcl::tls socket` opens a TLS 1.3 connection to a server and gives a channel. The script reads and writes the channel with `gets`, `read`, `puts`, and `close`, as a channel of `socket`. The TLS code is part of ztcl: the record layer, the handshake, the X.509 chain checks, and the trust stores are Zig code in the program. [References](../references/stdlib.md#tls) lists the RFCs and the test sets.

> [!NOTE]
> `ztcl::tls` has the client only.

```tcl
package require ztcl::tls
set s [ztcl::tls socket example.com 443]
puts -nonewline $s "GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n"
flush $s
puts [gets $s]   ;# HTTP/1.1 200 OK
close $s
```

The module needs the capabilities `socket` and `channels`. The `ztcl` program turns them on with `--allow socket,channels`. The network policy of the embedder applies as it does to `socket`: the default policy allows loopback addresses only, so the example above also needs `--net any` or a rule for the host.

## Synopsis

```tcl
ztcl::tls socket ?-async? ?-servername NAME? ?-alpn PROTOCOLS? ?-cadata PEM? ?-verify BOOLEAN? ?-timeout MS? HOST PORT
```

The command connects to `HOST` on `PORT` with TCP and runs the handshake before it returns. It gives the name of the channel, such as `sock3`. A failed handshake closes the connection and gives an error.

| Option | Default | Description |
|---|---|---|
| `-async` | | No effect, as the handshake ends before the command returns. `http::geturl` gives it to the command of `http::register` for a request with `-timeout`. |
| `-servername NAME` | `HOST` | The DNS name for SNI and for the check of the certificate. Use it when `HOST` is an address. |
| `-alpn PROTOCOLS` | none | A list of up to 8 ALPN protocols, such as `{h2 http/1.1}`. |
| `-cadata PEM` | the store of the system | The trust anchors as PEM text. The store of the system is not used then. |
| `-verify BOOLEAN` | `1` | With `0`, the chain and the host name are not checked. The signature of the handshake is always checked. Use `0` for tests only. |
| `-timeout MS` | `0` | The limit in milliseconds of the name lookup, the TCP connection, and the handshake together. When the time ends first, the command gives the error `ZTCL TLS TIMEOUT` and closes the connection. For `import` it is the limit of the handshake. `0` is no limit. Reads and writes after the handshake have no limit of this option. |

### Start TLS on an open socket

`ztcl::tls import CHANNEL ?options?` runs the handshake on a socket that is connected already, as STARTTLS of SMTP and XMPP does: the script sends the command in plain text, reads the answer, and then imports the channel. The channel must block and have no read data that waits. Give `-servername` for the check of the certificate, or `-verify 0`. Give `-timeout MS` to limit the handshake, as the script limits each read: a timeout leaves the channel open, and the script closes it.

```tcl
set s [socket mail.example.com 587]
# ... EHLO, then STARTTLS and its answer 220 ...
ztcl::tls import $s -servername mail.example.com
```

`ztcl::tls status CHANNEL` gives a dict of the connection: `version`, `cipher`, `sbits`, `alpn`, and the `subject`, `issuer`, `notBefore`, `notAfter`, `serialNumber`, `sha1_hash`, `sha256_hash`, and `certificate` (PEM) of the server.

### The package tls of tcltls

Scripts written for the C extension tcltls run with `package require tls`: `tls::socket`, `tls::import`, `tls::status`, `tls::handshake`, `tls::init`, and `http::register https 443 ::tls::socket` work over `ztcl::tls`. It also needs the capability `package`. The client checks the certificate of the server by default, where tcltls checks it only with `-require 1`; `-require 0` turns the check off. An option that needs TLS 1.2 or older, an OpenSSL cipher list, a client certificate, a server, or a callback is an error. The [reference](../reference/tls.tcl) has each command.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::tls)
[//]: # (end commands)

## The checks

The client offers the hybrid post-quantum group X25519MLKEM768 first, then X25519, P-384, and P-256 last, for the key exchange. It sends a key share for X25519MLKEM768 and one for X25519, so a server with no post-quantum group needs no HelloRetryRequest. P-256 is for compatibility only ([ztcl#2171](https://github.com/beetlebugorg/ztcl/issues/2171)). The client offers the suites AES-128-GCM, AES-256-GCM, and ChaCha20-Poly1305. It checks the chain of the server with the rules of RFC 5280, the host name with the rules of RFC 6125, and the dates against the clock of the host.

The trust anchors come from the store of the system, which loads once for each process:

- Linux: the CA bundle file of the distribution.
- macOS: the keychain.
- Windows: the ROOT store.

A server that closes the TCP connection with no `close_notify` alert gives the end of the data, and `eof` gives 1. Many HTTP servers close in this way.

## Errors

| Error code | Cause |
|---|---|
| `ZTCL TLS CERTIFICATE REASON` | The chain or the host name did not pass the checks. `REASON` is, for example, `UnknownIssuer`, `HostName`, or `Expired`. |
| `ZTCL TLS ALERT NAME` | The server sent a fatal alert, such as `handshake_failure`. |
| `ZTCL TLS ERROR ALERT` | The client found an error in the data of the server and sent the alert `ALERT`, such as `unexpected_message` for data that is no TLS. `ALERT` is `none` for an error with no alert. |
| `ZTCL TLS EOF` | The server closed the connection in the handshake. |
| `ZTCL NET DENIED` | The network policy does not allow the host. |

```tcl
catch {ztcl::tls socket -servername wrong.example 127.0.0.1 8443} msg opts
puts $msg                          ;# TLS handshake failed: the certificate is not for the host name (HostName)
puts [dict get $opts -errorcode]   ;# ZTCL TLS CERTIFICATE HostName
```

## Limits of this version

- A TLS channel reads in non-blocking mode after `fconfigure $s -blocking 0`, and `fileevent readable` fires when a whole record or decrypted bytes wait, so `http::geturl` keeps `-timeout` and `-command` on `https`. A write sends all of its bytes before it returns, in both modes. With a transform such as `zlib push` on the TLS channel, `-blocking 0` gives an error.
- A TLS channel cannot move to another thread with `thread::transfer`.
- The client sends no certificate. A server that asks for one gets an empty Certificate message.
- There is no session resumption and no 0-RTT data.
- WebAssembly builds do not have the module.
