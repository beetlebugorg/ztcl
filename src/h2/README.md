# HTTP/2, server side

This folder speaks HTTP/2 to a client: it splits the byte stream into frames, unpacks the compressed headers, and calls a handler once for each request. It has no sockets and no Tcl. The caller moves the bytes, so the same code works on plain TCP and on TLS.

No Tcl command uses it yet. Its users today are a test server ([serve.zig](serve.zig)) and the TLS adapter ([src/tls/h2.zig](../tls/h2.zig)).

## How it works

Follow one GET request:

1. The caller reads bytes from the socket and passes them to `Conn.feed` in [conn.zig](conn.zig). It returns how many bytes it used. An incomplete frame at the end stays with the caller.
2. `Conn.onFrame` checks the frame with `frame.check` ([frame.zig](frame.zig)), then calls the function for its type. For a request that is `onHeaders`, then `onBlock`.
3. `onBlock` decompresses the headers with the `Decoder` of [hpack.zig](hpack.zig) and checks them.
4. The handler of the caller runs with a `Request`. It answers with `Conn.respond`, at once or later.
5. The caller sends what `Conn.pending` returns, then reports the count of sent bytes with `Conn.sent`.

A large response waits inside the connection when the client's flow control window is full. It continues when the client opens the window again.

## Where to look

| To change | Open |
|---|---|
| A limit, such as the streams for each connection | `Limits` in [conn.zig](conn.zig) |
| How a request is read or answered | [conn.zig](conn.zig) |
| A rule for one frame alone, such as its size | `check` in [frame.zig](frame.zig) |
| Header compression | [hpack.zig](hpack.zig) |
| The static table or the Huffman code | `tools/gen/hpack-tables.tcl`, which writes [hpack_tables.zig](hpack_tables.zig) |

## What to watch out for

- The slices of a `Request` are valid until the handler returns or calls `respond`, whichever is first. Copy what you need for later.
- `respondRef` sends the body without a copy, so the body must stay in memory, with no change, until `Conn.deinit`. `respond` makes a copy.
- Every header block must go through the decoder, even for a stream that you reject. Both sides keep a shared table of recent headers, and a skipped block breaks each later request on the connection.
- The limits are there for known attacks, such as floods of resets or of `CONTINUATION` frames. Read the top of `conn.zig` before you raise one.

## How to test it

`zig build test` runs [conn_test.zig](conn_test.zig) and [hpack_test.zig](hpack_test.zig). `zig build h2-tls-test` runs HTTP/2 over TLS in memory. On Linux you can also try a real client:

```sh
zig build h2-serve -- --port 8080
curl --http2-prior-knowledge http://127.0.0.1:8080/
```

`zig build hpack-fuzz -- --seconds 60` feeds random blocks to the header decoder.

## Read more

- [The task of the header compression](../../docs/dev/stdlib-tasks/28-hpack.md) and [of the server](../../docs/dev/stdlib-tasks/29-h2-server.md)
- [The plan of the standard library](../../docs/dev/stdlib.md)
