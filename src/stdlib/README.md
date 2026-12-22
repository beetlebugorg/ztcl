# HTTP/1.1 server parser

This folder has one library today: `http1/`, the server side of HTTP/1.1 on plain bytes. It reads a request from a buffer and writes a response. It opens no socket, allocates no memory, and has no Tcl in it. In this repository, only its own tests and its fuzzer call it: no command uses it yet.

The name `stdlib` comes from the target layout in [the architecture page](../../docs/dev/architecture.md): libraries with no Tcl go here over time. Today, most of them are still in folders of their own, such as `src/tls/` and `src/h2/`.

## How it works

A server gets the bytes of `GET / HTTP/1.1` in two pieces:

1. It calls `parseRequest` in `http1/server.zig` with the first piece. The request is not complete, so the result is `incomplete` with a `Progress` value.
2. It reads more bytes into the same buffer and calls `parseRequest` again with that progress. The parser continues from there and does not scan the earlier lines again.
3. The result is a `Request`. The method, the target, and the headers are slices of the buffer.
4. `writeResponse` writes the answer.

## Where to look

| To change | Open |
|---|---|
| A size limit | `http1/server.zig`: `Limits` |
| The status code for a bad request | `http1/server.zig`: `errorStatus` |
| A rule of the parser | `http1/server.zig`: `parseRequest`, with the RFC sections in the comment at the top |

## What to watch out for

- The parser is strict on purpose. A request that two programs read in two ways is a way to attack a server. Do not relax a rule to accept a broken client.
- The result must not depend on how the bytes arrive. One piece and many pieces must give the same request.
- The slices of a request are valid only while the buffer stays as it is. A chunked body moves inside the buffer.

## How to test it

```sh
zig build http1-test
zig build http1-fuzz -- --seconds 10    # Linux only
```

`server_tests.zig` has a test for each kind of request that the parser must refuse. `fuzz.zig` compares random requests in one piece and in many pieces.
