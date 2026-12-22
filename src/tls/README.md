# TLS 1.3

This folder is ztcl's own TLS 1.3. It encrypts a connection, proves that the server is the one you asked for, and reads the certificates that the proof needs. The primitives, such as AES and X25519, come from `std.crypto` of Zig. The protocol on top of them is the code here.

A Tcl script has the client only: `ztcl::tls socket`, and `ztcl::tls import` for a socket that is connected already. The server side exists in Zig, and today only the tests and the HTTP/2 test server use it.

## How it works

Follow `ztcl::tls socket example.com 443`:

1. `cmdSocket` in [cmd.zig](cmd.zig) reads the options and builds a client with `newTls`. The trusted root certificates come from the system through [roots.zig](roots.zig), or from `-cadata`.
2. The same function opens the TCP connection with the code of the plain `socket` command, so the network policy of the embedder applies here too.
3. `Tls.handshake` sends the first message (`Client.hello`), then reads one record at a time and gives it to `Client.handleRecord` in [client.zig](client.zig). That function writes the reply and returns an event.
4. During the handshake, [schedule.zig](schedule.zig) derives the keys, [chain.zig](chain.zig) checks the certificate chain and the host name, and [crypto.zig](crypto.zig) checks the signature.
5. After the handshake, a filter goes on the Tcl channel. `gets` and `puts` now pass through [record.zig](record.zig), which opens and seals each record.

The client and the server do no I/O. The caller gives them bytes and sends the bytes that they write. That is why a test can replay a full handshake from a file.

## Where to look

| To change | Open |
|---|---|
| An option of `ztcl::tls`, or an error message | [cmd.zig](cmd.zig) |
| What the client offers, or a step of the handshake | [client.zig](client.zig), and [server.zig](server.zig) for the other side |
| A certificate rule: dates, names, constraints | [chain.zig](chain.zig) |
| Which certificate fields are read | [x509.zig](x509.zig), on the DER reader of [der.zig](der.zig) |
| Where the trusted roots come from | [roots.zig](roots.zig) |
| A signature scheme or a key exchange | [crypto.zig](crypto.zig) |
| The speed of AES-GCM | [aead.zig](aead.zig), then [src/crypto](../crypto/README.md) |
| HTTP/2 over TLS | [h2.zig](h2.zig), then [src/h2](../h2/README.md) |

## What to watch out for

- All input is hostile. Read certificates with `der.zig`. The DER reader of the Zig standard library has no bounds checks.
- When the handshake fails, the client writes an alert and then returns the error. Send the bytes in the writer before you handle the error, as `Tls.step` does.
- Each key has a limit on its record count. `record.zig` returns `error.KeyLimit` at the limit, and `needsUpdate` is true before it.
- `aead.zig` picks fast AES code by asking the CPU at run time. A CPU feature that it has no check for makes it fall back to the slower code of `std.crypto`, with no error from the build.
- `-verify 0` skips the certificate chain and the host name. It is for tests.

## How to test it

```sh
zig build tls-test          # the unit tests; zig build test runs them too
zig build tls-vectors       # the key schedule and the records against the traces of RFC 8448
zig build tls-server-test   # the server
zig build x509-fuzz -- --seconds 60
```

[client_vectors.zig](client_vectors.zig) and [server_vectors.zig](server_vectors.zig) replay the RFC traces byte for byte. The test of the Tcl command against a real server on loopback is [src/tls_package_tests.zig](../tls_package_tests.zig). Two larger sets need a download first: the top of [wycheproof.zig](wycheproof.zig) and of [limbo.zig](limbo.zig) has the commands.

## Read more

- [The module page](../../docs/modules/tls.md), for script authors
- [The speed of TLS](../../docs/dev/tls-speed.md)
- [The RFCs and test sets](../../docs/references/stdlib.md)
