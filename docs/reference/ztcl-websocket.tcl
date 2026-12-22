# The command reference: ztcl::websocket. The format is in
# docs/dev/reference-format.md.

command ztcl::websocket {
    area ztcl
    since 1.0.0-beta.12
    capability socket
    flags {--allow package,channels,socket,event,clock}
    setup {
        package require ztcl::websocket
        # The server of the examples, on the loopback address. It sends each message back, with the same type.
        proc reply {tok type data} {
            if {$type ne "close"} {ztcl::websocket send $tok $type $data}
        }
        proc accept {tok} {ztcl::websocket onmessage $tok reply}
        set srv [ztcl::websocket server 0 accept]
        set url ws://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/chat
        # A server that never replies to the handshake.
        set mute [socket -server {apply {{ch addr port} {}}} -myaddr 127.0.0.1 0]
        set slow ws://127.0.0.1:[lindex [fconfigure $mute -sockname] 2]/
    }
    synopsis {ztcl::websocket SUBCOMMAND ?ARG ...?}
    summary {Connects to a WebSocket server or serves WebSocket connections, and sends and receives messages.}
    description {
        A WebSocket client and server (RFC 6455) on the sockets of ztcl, as a package of Tcl code. `connect` opens a connection to a `ws://` or `wss://` URL, and `server` listens for connections. Each connection is a token: the name of an array in the namespace `::ztcl::websocket`. `send`, `recv`, `ping`, `close`, `onmessage`, and `state` take the token. A client and a server have the same commands.

        The socket does not block. A readable event reads the bytes and removes each whole frame from them. A ping gets its pong at once, a close frame gets its answer, and the parts of a fragmented message join. Each whole message goes to the queue of the connection, or to the script of `-onmessage`. `recv` and `close` wait in the event loop, so a client and a server in one interpreter work together. A client masks each frame that it sends, and a server does not, as the RFC says. A frame with the wrong mask closes the connection with the code 1002.

        A message is `text` or `binary`. The package encodes text as UTF-8 on `send` and decodes it on `recv`. A text message or a close reason that is not valid UTF-8 closes the connection with the code 1007. The limit of a frame (`-maxframe`, 16 MiB by default) and the limit of a message (`-maxmessage`, 64 MiB by default) close the connection with the code 1009.

        Load the package with `package require ztcl::websocket`. It needs the capabilities `package`, `socket`, `channels`, `event`, and `clock`, and the package of the same name `ztcl::crypto` for the SHA-1 of the handshake. Without the capabilities `socket` and `event`, `package require` gives an error with the code `ZTCL WEBSOCKET CAPABILITY`. The network policy of the embedder applies to each address: the default policy allows loopback addresses only. `wss://` URLs use `tls::socket` of the [tls](modules/tls/) package.

        The setup of the examples starts a server on the loopback address at `$url`. It sends each message back with the same type. The address `$slow` has a server that never answers the handshake.
    }
    returns {The result of the subcommand.}
    page modules/websocket/
    see {socket vwait ztcl::tls ztcl::cdp}
    example {
        set c [ztcl::websocket connect $url]
        ztcl::websocket send $c hello
        set m [ztcl::websocket recv $c]
        ztcl::websocket close $c
        set m
    } {text hello}
    error {ztcl::websocket} {wrong # args: should be "ztcl::websocket subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::websocket bogus} {unknown or ambiguous subcommand "bogus": must be accept, close, connect, onmessage, ping, recv, send, server, or state} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand connect {
        synopsis {ztcl::websocket connect URL ?-timeout MS? ?-headers DICT? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT?}
        summary {Opens a WebSocket connection to a server and gives its token.}
        description {
            Opens a TCP connection to the host of the URL, sends the HTTP request of the handshake with a random key, and checks the answer. The status must be 101 and `Sec-WebSocket-Accept` must be the base64 of the SHA-1 of the key and the GUID of the RFC. The URL has the form `ws://HOST?:PORT?/PATH` or `wss://...`. The port is 80 for `ws` and 443 for `wss`, and the path is `/` when the URL has none. An IPv6 address goes in square brackets.

            The URL goes in the request line, so a URL with a control character (CR, LF, NUL, or another below space) is an error before any connection. A name or a value of `-headers` with a control character is an error too, and so is a name with a colon.

            The errors: `ZTCL WEBSOCKET URL` for a URL of another form or with a control character, `ZTCL WEBSOCKET OPTION` for a wrong option, `ZTCL WEBSOCKET HANDSHAKE` when the server gives another status, a wrong accept key, or no answer line, `ZTCL WEBSOCKET TIMEOUT` when the server does not answer in the time, and `ZTCL NET DENIED` when the network policy does not allow the address. A failed `connect` closes its socket.

            In the browser (`ztcl-host.wasm` with the group `web:websocket`), `connect` makes a `WebSocket` of the page and gives the token at once, in the state `connecting`. `-protocols LIST` gives the subprotocols there, and `-headers` is an error. The page of the module has each difference in the browser.
        }
        returns {The token of the connection.}
        see {{ztcl::websocket send} {ztcl::websocket recv} socket}
        argument URL {
            type URL
            summary {The address of the server: `ws://` or `wss://`.}
        }
        option -timeout {
            type integer
            value MS
            default 10000
            summary {The time in milliseconds that the handshake can take.}
            description {
                The time covers the whole handshake: the request and the answer line and headers of the server. A server that does not answer in the time gives the error `ZTCL WEBSOCKET TIMEOUT`. The time of the TCP connect itself is not in it.
            }
            example {catch {ztcl::websocket connect $slow -timeout 100}} 1
            error {ztcl::websocket connect ws://127.0.0.1:1/ -timeout} {missing value for option "-timeout"} {ZTCL WEBSOCKET OPTION}
        }
        option -headers {
            type dict
            value DICT
            default {}
            summary {More header lines of the request, as a dict of names and values, such as a cookie or an `Origin`.}
            description {
                Each name and value becomes one header line `NAME: VALUE`. The package adds `Host`, `Upgrade`, `Connection`, `Sec-WebSocket-Key`, and `Sec-WebSocket-Version`. Do not give these names.
            }
            example {
                set c [ztcl::websocket connect $url -headers {Origin http://example.test X-Token abc}]
                ztcl::websocket close $c
            } {}
            error {ztcl::websocket connect ws://127.0.0.1:1/ -headers} {missing value for option "-headers"} {ZTCL WEBSOCKET OPTION}
        }
        option -maxframe {
            type integer
            value N
            default 16777216
            summary {The largest payload of one frame in bytes.}
            description {
                A frame that is larger gets no read: the connection sends a close frame with the code 1009 and closes. `recv` gives the `close` message then.
            }
            example {
                set c [ztcl::websocket connect $url -maxframe 50]
                ztcl::websocket send $c [string repeat x 100]
                set m [ztcl::websocket recv $c]
                list [lindex $m 0] [lindex $m 1 0]
            } {close 1009}
            error {ztcl::websocket connect ws://127.0.0.1:1/ -maxframe} {missing value for option "-maxframe"} {ZTCL WEBSOCKET OPTION}
        }
        option -maxmessage {
            type integer
            value N
            default 67108864
            summary {The largest message in bytes, with its fragments joined.}
            description {
                The limit applies to one frame and to the sum of the fragments of a message. A larger message closes the connection with the code 1009, as for `-maxframe`.
            }
            example {
                set c [ztcl::websocket connect $url -maxmessage 50]
                ztcl::websocket send $c [string repeat x 100]
                set m [ztcl::websocket recv $c]
                list [lindex $m 0] [lindex $m 1 0]
            } {close 1009}
            error {ztcl::websocket connect ws://127.0.0.1:1/ -maxmessage} {missing value for option "-maxmessage"} {ZTCL WEBSOCKET OPTION}
        }
        option -onmessage {
            type script
            value SCRIPT
            default {}
            summary {A script that gets each message: the token, the type, and the data.}
            description {
                With `-onmessage`, the messages do not go to the queue, and `recv` is an error. The script runs from the event loop with the arguments token, type (`text`, `binary`, or `close`), and data. For `close`, the data is the list of the code and the reason.
            }
            example {
                proc seen {tok type data} {lappend ::seen $type $data}
                set c [ztcl::websocket connect $url -onmessage seen]
                ztcl::websocket send $c hi
                after 100 {set ::go 1}
                vwait ::go
                ztcl::websocket close $c
                set ::seen
            } {text hi}
            error {ztcl::websocket connect ws://127.0.0.1:1/ -onmessage} {missing value for option "-onmessage"} {ZTCL WEBSOCKET OPTION}
        }
        example {
            set c [ztcl::websocket connect $url]
            set s [lindex [ztcl::websocket state $c] 0]
            ztcl::websocket close $c
            set s
        } open
        error {ztcl::websocket connect http://127.0.0.1/} {bad URL "http://127.0.0.1/": must be ws://HOST?:PORT?/PATH or wss://...} {ZTCL WEBSOCKET URL}
        error {ztcl::websocket connect ws://127.0.0.1:1/ -bogus 1} {bad option "-bogus": must be -timeout, -headers, -maxframe, -maxmessage, -onmessage} {ZTCL WEBSOCKET OPTION}
    }

    subcommand accept {
        synopsis {ztcl::websocket accept SOCK HEADERS ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT? ?-origin LIST?}
        summary {Takes over a socket that an HTTP server of the script accepted, and gives the token.}
        description {
            For an HTTP server of the script on `socket -server`: the server reads the request line and the headers, routes the path, and gives a request for a WebSocket to `accept` with its socket SOCK and the dict of its headers HEADERS. The names of the headers can be in any case. `accept` checks that the request has `Upgrade: websocket` and a `Sec-WebSocket-Key`, sends the answer `101 Switching Protocols` with `Sec-WebSocket-Accept`, and gives the token of a server connection. The HTTP server and the WebSocket share one port.

            A request that does not ask for a WebSocket gives the error `ZTCL WEBSOCKET HANDSHAKE`, and the socket stays open: the script answers `400` and closes it. The options are those of `server`.

            With `-origin LIST`, a request whose `Origin` header is not in LIST gets `403 Forbidden`, and `accept` closes the socket and gives the error `ZTCL WEBSOCKET ORIGIN`. A request with no `Origin` header, as from a native client, passes.
        }
        returns {The token of the connection.}
        see {{ztcl::websocket server} socket}
        argument SOCK {
            type channel
            summary {A socket that a `socket -server` of the script accepted, after the headers of the request.}
        }
        argument HEADERS {
            type dict
            summary {The headers of the request, as names and values.}
        }
        example {
            proc http {sock addr port} {
                fconfigure $sock -translation crlf
                gets $sock
                set h {}
                while {[gets $sock l] > 0} {regexp {^([^:]+):\s*(.*)$} $l -> k v; lappend h $k $v}
                ztcl::websocket accept $sock $h -onmessage reply
            }
            set web [socket -server http -myaddr 127.0.0.1 0]
            set c [ztcl::websocket connect ws://127.0.0.1:[lindex [fconfigure $web -sockname] 2]/chat]
            ztcl::websocket send $c hello
            set m [ztcl::websocket recv $c]
            ztcl::websocket close $c
            close $web
            set m
        } {text hello} -note {An HTTP server of the script on its own port gives the request to `accept`, and the echo server of this page answers each message.}
        error {ztcl::websocket accept stdin {Host x}} {the request does not ask for a WebSocket: no header "Upgrade: websocket"} {ZTCL WEBSOCKET HANDSHAKE}
        error {ztcl::websocket accept stdin {Upgrade websocket}} {the request has no header Sec-WebSocket-Key} {ZTCL WEBSOCKET HANDSHAKE}
        error {ztcl::websocket accept stdin {Host}} {the headers are not a dict: "Host"} {ZTCL WEBSOCKET OPTION}
        error {ztcl::websocket accept stdin} {wrong # args: should be "ztcl::websocket accept sock headers ?arg ...?"} {TCL WRONGARGS}
        option -maxframe {
            type {integer}
            summary {Sets the largest payload of one frame in bytes.}
        }
        option -maxmessage {
            type {integer}
            summary {Sets the largest message in bytes, with its fragments joined.}
        }
        option -onmessage {
            type {script}
            summary {Sets the command prefix that gets each message.}
        }
        option -origin {
            type {list}
            summary {Sets the allowed values of the Origin header: a request with another value gets 403.}
        }
    }

    subcommand server {
        synopsis {ztcl::websocket server PORT COMMAND ?-host HOST? ?-maxframe N? ?-maxmessage N? ?-onmessage SCRIPT? ?-timeout MS? ?-origin LIST?}
        summary {Listens for WebSocket connections and calls a command with the token of each.}
        description {
            Listens on PORT with `socket -server`. PORT 0 gives a free port. For each connection, it reads the request of the handshake and answers it. A request that is no WebSocket upgrade, or that has no key, gets `400 Bad Request` and a close. With `-origin LIST`, a request whose `Origin` header is not in LIST gets `403 Forbidden` and a close. A request with no `Origin` header, as from a native client, passes. A browser always sends the `Origin` of its page, so `-origin` keeps the pages of other sites from a server on a local address. The server then calls COMMAND from the event loop with the token as its one argument. A script gets the token and sets `onmessage`, or reads with `recv`.

            The options are as for `connect`, with `-host` for the address to listen on (`127.0.0.1` by default) and `-timeout` for the time that a client can take to send its request (10000 ms by default). The options `-maxframe`, `-maxmessage`, and `-onmessage` are the defaults of each connection. A server gives no mask, and it closes a connection with the code 1002 for a frame with no mask.

            The result is the listening socket. `fconfigure SOCKET -sockname` gives the address and the port, and `close SOCKET` stops the server. It does not close the connections that exist.
        }
        returns {The listening socket.}
        see {{ztcl::websocket connect} socket}
        argument PORT {
            type integer
            summary {The TCP port, or 0 for a free port.}
        }
        argument COMMAND {
            type script
            summary {The command prefix that gets the token of each new connection.}
        }
        example {
            set s [ztcl::websocket server 0 accept]
            set port [lindex [fconfigure $s -sockname] 2]
            close $s
            string is integer $port
        } 1
        error {ztcl::websocket server 0} {wrong # args: should be "ztcl::websocket server port command ?arg ...?"} {TCL WRONGARGS}
        error {ztcl::websocket server 0 accept -bogus 1} {bad option "-bogus": must be -host, -maxframe, -maxmessage, -onmessage, -timeout, -origin} {ZTCL WEBSOCKET OPTION}
        option -host {
            type {string}
            summary {Sets the address to listen on.}
        }
        option -maxframe {
            type {integer}
            summary {Sets the largest payload of one frame in bytes.}
        }
        option -maxmessage {
            type {integer}
            summary {Sets the largest message in bytes, with its fragments joined.}
        }
        option -onmessage {
            type {script}
            summary {Sets a script that gets each message: the token, the type, and the data.}
        }
        option -timeout {
            type {integer}
            summary {Sets the time in milliseconds that a client can take to send its request.}
        }
        option -origin {
            type {list}
            summary {Sets the allowed values of the Origin header: a request with another value gets 403, and with no `-origin` there is no check.}
        }
    }

    subcommand send {
        synopsis {ztcl::websocket send TOKEN ?text|binary? DATA}
        summary {Sends one message.}
        description {
            Sends DATA as one frame. A `text` message (the default) is encoded as UTF-8, and a `binary` message sends each character below 256 as one byte. A client masks the frame with 4 random bytes. The length goes in 7, 16, or 64 bits by its size. The call returns when the bytes are written to the socket.

            A connection that is not open gives the error `ZTCL WEBSOCKET CLOSED` with the code and the reason of the close. A token that does not exist gives `ZTCL WEBSOCKET TOKEN`.
        }
        returns {An empty string.}
        see {{ztcl::websocket recv}}
        argument TOKEN {
            type token
            summary {The connection.}
        }
        argument TYPE {
            type {text or binary}
            optional
            default text
            summary {The type of the message.}
        }
        argument DATA {
            type string
            summary {The message.}
        }
        example {
            set c [ztcl::websocket connect $url]
            ztcl::websocket send $c binary [binary format c3 {1 2 255}]
            lassign [ztcl::websocket recv $c] type data
            ztcl::websocket close $c
            list $type [binary encode hex $data]
        } {binary 0102ff}
        error {ztcl::websocket send nosuch hi} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
        error {ztcl::websocket send} {wrong # args: should be "ztcl::websocket send tok ?arg ...?"} {TCL WRONGARGS}
        error {
            set c [ztcl::websocket connect $url]
            ztcl::websocket send $c number 1
        } {bad type "number": must be text or binary} {ZTCL WEBSOCKET TYPE}
    }

    subcommand recv {
        synopsis {ztcl::websocket recv TOKEN ?-timeout MS?}
        summary {Waits for the next message and gives it.}
        description {
            Gives the first message of the queue. With an empty queue, it waits in the event loop until a message comes, or until the time ends. A timeout is an error with the code `ZTCL WEBSOCKET TIMEOUT`. The result is a list of two elements: `text` or `binary` and the data, or `close` and a list of the code and the reason. A connection that ends with no close frame gives the code 1006. After the `close` message, the connection is closed, and `state` gives the code.

            A connection that has an `-onmessage` script has no queue, and `recv` gives the error `ZTCL WEBSOCKET MODE`.

            The queue of `recv` has a limit of about `-maxmessage` bytes, with 64 bytes more for each message. Over it, the connection reads no more from the socket until `recv` takes messages, so the peer waits and no message is lost. In that time, the connection answers no ping and does not see a close. The token and the socket of a peer that left stay until `recv` takes the messages, or until `close`. A server whose script needs no messages uses `-onmessage`.
        }
        returns {The list of the type and the data.}
        see {{ztcl::websocket onmessage} {ztcl::websocket state}}
        argument TOKEN {
            type token
            summary {The connection.}
        }
        option -timeout {
            type integer
            value MS
            default 10000
            summary {The time in milliseconds that `recv` waits for a message.}
            description {
                The time starts at the call. A message that is in the queue is given at once, with no wait. A timeout does not close the connection.
            }
            example {
                set c [ztcl::websocket connect $url]
                catch {ztcl::websocket recv $c -timeout 100} m o
                ztcl::websocket close $c
                list $m [dict get $o -errorcode]
            } {{no message in 100 ms} {ZTCL WEBSOCKET TIMEOUT}}
            error {
                set c [ztcl::websocket connect $url]
                ztcl::websocket recv $c -timeout
            } {missing value for option "-timeout"} {ZTCL WEBSOCKET OPTION}
        }
        example {
            set c [ztcl::websocket connect $url]
            ztcl::websocket send $c "café"
            set m [ztcl::websocket recv $c]
            ztcl::websocket close $c
            list [lindex $m 0] [string length [lindex $m 1]]
        } {text 4}
        error {ztcl::websocket recv nosuch} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
        error {
            set c [ztcl::websocket connect $url -onmessage {apply {{args} {}}}]
            ztcl::websocket recv $c
        } {the connection has -onmessage} {ZTCL WEBSOCKET MODE}
    }

    subcommand ping {
        synopsis {ztcl::websocket ping TOKEN ?DATA?}
        summary {Sends a ping frame.}
        description {
            Sends a ping with DATA as its payload (up to 125 bytes). The peer answers with a pong. The package does not give a pong to the script. It answers each ping that it gets with a pong at once, so a script needs no code for it. A payload of more than 125 bytes is an error with the code `ZTCL WEBSOCKET PING`.
        }
        returns {An empty string.}
        see {{ztcl::websocket state}}
        argument TOKEN {
            type token
            summary {The connection.}
        }
        argument DATA {
            type string
            optional
            default {}
            summary {The payload of the ping.}
        }
        example {
            set c [ztcl::websocket connect $url]
            ztcl::websocket ping $c hi
            ztcl::websocket close $c
        } {}
        error {
            set c [ztcl::websocket connect $url]
            ztcl::websocket ping $c [string repeat x 126]
        } {a ping has 125 bytes at most} {ZTCL WEBSOCKET PING}
        error {ztcl::websocket ping nosuch} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
    }

    subcommand close {
        synopsis {ztcl::websocket close TOKEN ?CODE? ?REASON?}
        summary {Closes the connection and frees its token.}
        description {
            Sends a close frame with CODE (1000 by default) and REASON, and waits up to 1 second in the event loop for the close frame of the peer. Then it closes the socket and frees the token. Each other command gives the error `ZTCL WEBSOCKET TOKEN` for the token after that. The script of `-onmessage` gets no more messages of the token after the call of `close`, and no `close` message for it.

            `close` of a connection that the peer closed already only frees the token. Close each token that `connect` gave, also after a `close` message, to free its array.
        }
        returns {An empty string.}
        see {{ztcl::websocket state}}
        argument TOKEN {
            type token
            summary {The connection.}
        }
        argument CODE {
            type integer
            optional
            default 1000
            summary {The status code of the close frame, such as 1000 (normal) or 4000 and above for a code of the application.}
        }
        argument REASON {
            type string
            optional
            default {}
            summary {The text of the close frame, up to 123 bytes in UTF-8.}
        }
        example {
            set c [ztcl::websocket connect $url]
            ztcl::websocket close $c 4000 done
            catch {ztcl::websocket state $c} m
            string match {no connection *} $m
        } 1
        error {
            set c [ztcl::websocket connect $url]
            ztcl::websocket close $c 1000 [string repeat x 124]
        } {a close reason has 123 bytes at most} {ZTCL WEBSOCKET REASON}
        error {ztcl::websocket close nosuch} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
    }

    subcommand onmessage {
        synopsis {ztcl::websocket onmessage TOKEN ?SCRIPT?}
        summary {Sets or gives the script that gets the messages of a connection.}
        description {
            With a SCRIPT, sets the script of the connection. The messages that are in the queue go to the script at once, from the event loop. Each later message goes to the script, and not to the queue. The script gets the token, the type (`text`, `binary`, or `close`), and the data. With no SCRIPT, gives the script. It is an empty string for a connection with a queue.

            A server uses it in the command that `server` calls, to answer each message.
        }
        returns {The script, or an empty string when it sets one.}
        see {{ztcl::websocket recv}}
        argument TOKEN {
            type token
            summary {The connection.}
        }
        argument SCRIPT {
            type script
            optional
            summary {The script that gets the messages.}
            description {With no SCRIPT, the command gives the current script.}
        }
        example {
            set c [ztcl::websocket connect $url]
            set before [ztcl::websocket onmessage $c]
            ztcl::websocket onmessage $c {apply {{tok type data} {}}}
            set after [ztcl::websocket onmessage $c]
            ztcl::websocket close $c
            list [string length $before] $after
        } {0 {apply {{tok type data} {}}}}
        error {ztcl::websocket onmessage nosuch} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
        error {ztcl::websocket onmessage nosuch a b} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
    }

    subcommand state {
        synopsis {ztcl::websocket state TOKEN}
        summary {Gives the state of the connection and the code of its close.}
        description {
            Gives a list of three elements: the state (`open`, `closing`, or `closed`), the code of the close, and its reason. The code and the reason are empty while the connection is open. The code 1005 means that the close frame had no code, 1006 that the connection ended with no close frame, and 1002 and 1009 that the package closed the connection for a fault of the protocol or for a limit.
        }
        returns {The list of the state, the code, and the reason.}
        see {{ztcl::websocket recv} {ztcl::websocket close}}
        argument TOKEN {
            type token
            summary {The connection.}
        }
        example {
            set c [ztcl::websocket connect $url]
            set s [ztcl::websocket state $c]
            ztcl::websocket close $c
            set s
        } {open {} {}}
        error {ztcl::websocket state nosuch} {no connection "nosuch"} {ZTCL WEBSOCKET TOKEN}
    }
}
