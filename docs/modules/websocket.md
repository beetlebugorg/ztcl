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
ztcl::websocket server PORT COMMAND ?-host HOST? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT? ?-timeout MS? ?-origin LIST?
ztcl::websocket accept SOCK HEADERS ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT? ?-origin LIST?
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

`server` listens and calls `accept` with the token of each connection. A request with no upgrade gets `400 Bad Request`.

### Check the Origin

A browser page of any site can connect to a server on `127.0.0.1`, and the server cannot tell the page from a native client unless it checks the `Origin` header. A browser always sends the `Origin` of its page. Give the allowed values with `-origin LIST` to `server` or `accept`. A request with another `Origin` gets `403 Forbidden`, and the socket closes. `accept` also gives the error `ZTCL WEBSOCKET ORIGIN`. A request with no `Origin` header, as from a native client, passes. With no `-origin`, the server checks nothing. A server that gives private data must set `-origin`.

```tcl
set srv [ztcl::websocket server 8080 accept -origin {https://example.org http://localhost:8765}]
```

The `Origin` header is no authentication: a native program can send any value. Use it only to keep the pages of other sites out.
 A client and a server can run in one interpreter, because `connect` and `recv` wait in the event loop.

### Take over a socket of an HTTP server

A script that serves HTTP on its own `socket -server` reads the request line and the headers, routes the path, and gives a request for a WebSocket to `accept`. `accept` checks the headers, answers `101 Switching Protocols`, and gives the token of the connection. The HTTP server and the WebSocket share one port.

```tcl
proc serve {sock addr port} {
    fconfigure $sock -translation crlf
    set path [lindex [gets $sock] 1]
    set headers {}
    while {[gets $sock line] > 0} {
        regexp {^([^:]+):\s*(.*)$} $line -> name value
        lappend headers $name $value
    }
    if {$path eq "/chat"} {
        ztcl::websocket accept $sock $headers -onmessage reply
    } else {
        puts $sock "HTTP/1.1 404 Not Found\nContent-Length: 0\n"
        close $sock
    }
}
socket -server serve 8080
```

HEADERS is a dict of the headers of the request, with names in any case. A request with no `Upgrade: websocket` or no `Sec-WebSocket-Key` gives the error `ZTCL WEBSOCKET HANDSHAKE` and leaves the socket open, so the script can answer `400` and close it.

## Limits and closes

The limit of a frame is `-maxframe` (16 MiB), and the limit of a message with its fragments is `-maxmessage` (64 MiB). A larger frame or message closes the connection with the code 1009. A server that sends a masked frame, or a client that sends a frame with no mask, gets the code 1002, and so does a control frame that is a fragment or has more than 125 bytes. A text message or a close reason that is not valid UTF-8 closes the connection with the code 1007. A connection that ends with no close frame gives the code 1006.

The queue of `recv` has a limit of about `-maxmessage` bytes, with 64 bytes more for each message. Over it, the connection reads no more from the socket until `recv` takes messages, so the peer waits and no message is lost. In that time, the connection answers no ping and does not see a close. The token and the socket of a peer that left stay until `recv` takes the messages, or until `close`. A server whose script needs no messages uses `-onmessage`.

```tcl
lassign [ztcl::websocket state $c] state code reason
```

`close` sends a close frame, waits up to 1 second for the answer, and frees the token. The script of `-onmessage` gets no more messages of that token. Close each token, also after a `close` message.

## In the browser

In `ztcl-host.wasm`, `ztcl::websocket` uses the `WebSocket` of the page through the bridge [`web::`](web.md). The page grants the group `websocket`, and the commands are there with no `package require`:

```js
import { Interp } from "./ztcl.mjs";
import * as web from "./ztcl-web.mjs";
const tcl = await Interp.create("ztcl-host.wasm", { allow: ["web:websocket"], web });
```

```tcl
proc show {tok type data} {puts "$type: $data"}
set c [ztcl::websocket connect wss://echo.example.org/chat -onmessage show]
ztcl::websocket send $c "hello"
```

The same script with `-onmessage` runs in the `ztcl` program and in the page. The demo [WebSocket monitor](https://beetlebug.org/ztcl/playground/websocket.html) connects the page to a monitor server in the `ztcl` program on your computer. The server sends the CPU, memory, network, and process numbers of the machine as JSON once a second, and the page draws them and sends the commands `rate` and `top`. The server prints a line for each connect, command, and disconnect. Save [monitor-server.tcl](https://github.com/beetlebugorg/ztcl/blob/main/examples/websocket/monitor-server.tcl), start it with a release of `ztcl`, and give the demo the URL that it prints:

```sh
ztcl --allow package,socket,channels,event,clock,sysinfo monitor-server.tcl
```

In your own page, the package `@beetlebug/ztcl` of npm ([WebAssembly](../webassembly.md)) has `ztcl-host.wasm` and `ztcl-web.mjs`. Turn on the group with `allow: ["web:websocket"]` and `web` set to the module `ztcl-web.mjs`.

These are the differences in the page:

- **The group must be granted.** Without `web:websocket` in `allow`, there is no `ztcl::websocket`, and `web::new WebSocket` gives `web: the group "websocket" is not allowed`.
- **`connect` does not wait.** It gives the token at once, in the state `connecting`. `send` keeps each message until the connection opens, and then sends them in order. A failed connection gives a `close` message with the code 1006.
- **`recv` cannot wait.** A call of the page cannot stop until a message comes. `recv` gives the next message of the queue, and with an empty queue the error `ZTCL WEBSOCKET MODE`. Take the messages with `-onmessage`, or with `onmessage` after `connect`.
- **The events run only in `runEvents`.** The open, message, and close events of the WebSocket go into the queue of the interpreter, and the page runs them with `runEvents` (or `onEvents`). A page that stops the loop of its events gets no more messages.
- **No server.** A page cannot listen: `server` and `accept` give the error `ZTCL WEBSOCKET BROWSER`.
- **No `-headers`.** The browser sets the headers of the handshake, also the cookies of the site and `Origin`, so `-headers` gives the error `ZTCL WEBSOCKET BROWSER`. Give the subprotocols with `-protocols LIST`. `web::get` of the `protocol` attribute gives the subprotocol of the server.

  ```tcl
  set c [ztcl::websocket connect wss://chat.example.org/ -protocols {chat.v2 chat.v1} -onmessage show]
  ```

- **No `ws://` from an `https://` page.** The browser blocks such mixed content. Use `wss://`. The browser does the TLS with its own certificates, so `ztcl::tls` is not needed.
- **A binary message is bytes.** The backend sets `binaryType` to `arraybuffer`, and `-onmessage` gets the type `binary` with one character below 256 for each byte. `send TOKEN binary DATA` sends the bytes of DATA.
- **The limits.** `-timeout` and `-maxframe` are accepted and not used: the browser has its own timeout and gives each message whole. `-maxmessage` works: a message over the limit, in bytes of UTF-8 for text, is not delivered. The state becomes `closed 1009 {message too big}`, the queue or `-onmessage` gets `close {1009 {message too big}}`, and the page gets the close code 4009, because a script can send only 1000 and 3000 to 4999. The browser has already received the whole message, so the limit stops a script from using it and does not stop the memory use of the browser.
- **A close from the server frees the WebSocket.** At the close event, the package releases the handle of the WebSocket and its listeners. The token stays for `state` and `recv` until `close` frees it.
- **The close codes of a script.** The browser takes the code 1000 or a code from 3000 to 4999 from a script. Another code gives the error `ZTCL WEBSOCKET CODE`, and a reason of more than 123 bytes is an error of the browser. `close` does not wait: it starts the close and frees the token.

```tcl
ztcl::websocket close $c 4000 "the user left"
```

- **No ping.** The browser answers the pings of the server and sends none of its own: `ping` gives the error `ZTCL WEBSOCKET BROWSER`.
- **No backpressure on `send`.** `send` gives the message to the browser and does not wait. The browser keeps the bytes that it did not send yet in `bufferedAmount`. A script that sends much reads it before the next `send`:

```tcl
if {[web::get [set ${c}(web)] bufferedAmount] < 1048576} {ztcl::websocket send $c $chunk}
```

## Errors

| Error code | Cause |
|---|---|
| `ZTCL WEBSOCKET URL` | The URL is not `ws://` or `wss://`, or it has a control character (CR, LF, NUL, and the others below space). |
| `ZTCL WEBSOCKET OPTION` | A wrong option, or an option with no value. A name or value of `-headers` with a control character, or a name with a colon. |
| `ZTCL WEBSOCKET HANDSHAKE` | The server gave a status other than 101, a wrong `Sec-WebSocket-Accept`, or no answer. With `accept`: the headers do not ask for a WebSocket. |
| `ZTCL WEBSOCKET TIMEOUT` | The handshake or `recv` took more than its time. |
| `ZTCL WEBSOCKET TOKEN` | The token does not exist. |
| `ZTCL WEBSOCKET CLOSED` | The connection is not open. The message has the code and the reason. |
| `ZTCL WEBSOCKET TYPE` | The type is not `text` or `binary`. |
| `ZTCL WEBSOCKET MODE` | `recv` on a connection with `-onmessage`. In the browser: `recv` with an empty queue. |
| `ZTCL WEBSOCKET PING`, `ZTCL WEBSOCKET REASON` | A ping or a close reason is too long. |
| `ZTCL WEBSOCKET ORIGIN` | With `accept` and `-origin`: the `Origin` of the request is not in the list. |
| `ZTCL WEBSOCKET CAPABILITY` | The capabilities `socket` and `event` are off. |
| `ZTCL WEBSOCKET BROWSER` | In the browser: `server`, `accept`, `ping`, or `-headers`. |
| `ZTCL WEBSOCKET CODE` | In the browser: a close code other than 1000 or 3000 to 4999. |
| `ZTCL NET DENIED` | The network policy does not allow the address. |

## Limits of this version

- The handshake does not negotiate extensions or subprotocols, so there is no compression.
- A server checks the `Origin` header only with `-origin`.
- The WebAssembly builds do not have the package.
