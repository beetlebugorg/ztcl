# Module `ztcl::websocket`

`ztcl::websocket` is a WebSocket client and server (RFC 6455). The package is Tcl code on the sockets of ztcl, with the SHA-1 of [`ztcl::crypto`](crypto.md) for the handshake. A connection is a token. A script sends and receives text and binary messages with `send` and `recv`, or gets each message in a callback.

```tcl
package require ztcl::websocket
set c [ztcl::websocket connect ws://127.0.0.1:8080/chat]
ztcl::websocket send $c "hello"
lassign [ztcl::websocket recv $c -timeout 2000] type data
puts "$type $data"
ztcl::websocket close $c
```

The package needs the capabilities `package`, `socket`, `channels`, `event`, and `clock`. The `ztcl` program turns them on with `--allow package,socket,channels,event,clock`. Without `socket` or `event`, `package require ztcl::websocket` gives an error with the code `ZTCL WEBSOCKET CAPABILITY`. The network policy of the embedder applies as it does to `socket`: the default policy allows loopback addresses only. A `wss://` URL uses `tls::socket`, which needs the module [`ztcl::tls`](tls.md).

## Synopsis

```tcl
ztcl::websocket connect URL ?-timeout MS? ?-headers DICT? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT?
ztcl::websocket server PORT COMMAND ?-host HOST? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT? ?-timeout MS?
ztcl::websocket send TOKEN ?text|binary? DATA
ztcl::websocket recv TOKEN ?-timeout MS?
ztcl::websocket ping TOKEN ?DATA?
ztcl::websocket close TOKEN ?CODE? ?REASON?
ztcl::websocket onmessage TOKEN ?SCRIPT?
ztcl::websocket state TOKEN
```

The [reference](../reference/ztcl-websocket.tcl) has each subcommand and each option, with examples that run.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::websocket)

| Command | Description |
|---|---|
| [`ztcl::websocket connect URL ?-timeout MS? ?-headers DICT? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT?`](https://beetlebug.org/ztcl/reference/ztcl-websocket/connect/) | Opens a WebSocket connection to a server and gives its token. |
| [`ztcl::websocket server PORT COMMAND ?-host HOST? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT? ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-websocket/server/) | Listens for WebSocket connections and calls a command with the token of each. |
| [`ztcl::websocket send TOKEN ?text\|binary? DATA`](https://beetlebug.org/ztcl/reference/ztcl-websocket/send/) | Sends one message. |
| [`ztcl::websocket recv TOKEN ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-websocket/recv/) | Waits for the next message and gives it. |
| [`ztcl::websocket ping TOKEN ?DATA?`](https://beetlebug.org/ztcl/reference/ztcl-websocket/ping/) | Sends a ping frame. |
| [`ztcl::websocket close TOKEN ?CODE? ?REASON?`](https://beetlebug.org/ztcl/reference/ztcl-websocket/close/) | Closes the connection and frees its token. |
| [`ztcl::websocket onmessage TOKEN ?SCRIPT?`](https://beetlebug.org/ztcl/reference/ztcl-websocket/onmessage/) | Sets or gives the script that gets the messages of a connection. |
| [`ztcl::websocket state TOKEN`](https://beetlebug.org/ztcl/reference/ztcl-websocket/state/) | Gives the state of the connection and the code of its close. |

[//]: # (end commands)

## Messages

A message is `text` or `binary`. `send` encodes text as UTF-8. `recv` decodes it. A binary message has one byte for each character below 256. The result of `recv` is a list of two elements:

| Result | Meaning |
|---|---|
| `text DATA` | A text message. |
| `binary DATA` | A binary message. |
| `close {CODE REASON}` | The connection is closed. `state` gives the same code and reason. |

`recv` waits in the event loop, so other events run while it waits. A timeout is an error with the code `ZTCL WEBSOCKET TIMEOUT`, and it does not close the connection. A connection with `-onmessage` has no queue: its script gets the token, the type, and the data of each message, and `recv` is an error.

The package answers a ping with a pong, and joins the fragments of a message. A frame with a length of 126 or more bytes has the 16-bit or the 64-bit length of the RFC.

## A server

```tcl
proc accept {tok} {ztcl::websocket onmessage $tok reply}
proc reply {tok type data} {
    if {$type ne "close"} {ztcl::websocket send $tok $type $data}
}
set srv [ztcl::websocket server 0 accept]
set port [lindex [fconfigure $srv -sockname] 2]
```

`server` listens and calls `accept` with the token of each connection. A request with no upgrade gets `400 Bad Request`. A client and a server can run in one interpreter, because `connect` and `recv` wait in the event loop.

## Limits and closes

The limit of a frame is `-maxframe` (16 MiB), and the limit of a message with its fragments is `-maxmessage` (64 MiB). A larger frame or message closes the connection with the code 1009. A server that sends a masked frame, or a client that sends a frame with no mask, gets the code 1002. A connection that ends with no close frame gives the code 1006.

```tcl
lassign [ztcl::websocket state $c] state code reason
```

`close` sends a close frame, waits up to 1 second for the answer, and frees the token. Close each token, also after a `close` message.

## Errors

| Error code | Cause |
|---|---|
| `ZTCL WEBSOCKET URL` | The URL is not `ws://` or `wss://`. |
| `ZTCL WEBSOCKET OPTION` | A wrong option, or an option with no value. |
| `ZTCL WEBSOCKET HANDSHAKE` | The server gave a status other than 101, a wrong `Sec-WebSocket-Accept`, or no answer. |
| `ZTCL WEBSOCKET TIMEOUT` | The handshake or `recv` took more than its time. |
| `ZTCL WEBSOCKET TOKEN` | The token does not exist. |
| `ZTCL WEBSOCKET CLOSED` | The connection is not open. The message has the code and the reason. |
| `ZTCL WEBSOCKET TYPE` | The type is not `text` or `binary`. |
| `ZTCL WEBSOCKET MODE` | `recv` on a connection with `-onmessage`. |
| `ZTCL WEBSOCKET PING`, `ZTCL WEBSOCKET REASON` | A ping or a close reason is too long. |
| `ZTCL WEBSOCKET CAPABILITY` | The capabilities `socket` and `event` are off. |
| `ZTCL NET DENIED` | The network policy does not allow the address. |

## Limits of this version

- The package does not check that the text of a message is valid UTF-8.
- The handshake does not negotiate extensions or subprotocols, so there is no compression.
- A server does not check the `Origin` header.
- The WebAssembly builds do not have the package.
