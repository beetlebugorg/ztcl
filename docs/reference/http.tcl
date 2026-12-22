# The command reference: http. The format is in
# docs/dev/reference-format.md.

command http {
    area system
    since 1.0.0-beta.1
    capability package
    flags {--allow package,channels,socket,event,file}
    setup {
        package require http
        # The server of the examples, on the loopback address. Its reply has the method, the path, and the body of the
        # request, and a header X-Echo-NAME for each header NAME of the request. A path that starts with /missing gives 404.
        proc serve {ch addr port} {
            fconfigure $ch -blocking 0 -translation binary
            fileevent $ch readable [list reply $ch]
        }
        proc reply {ch} {
            append ::buf($ch) [read $ch]
            set i [string first "\r\n\r\n" $::buf($ch)]
            if {$i < 0} return
            set head [split [string map [list \r\n \n] [string range $::buf($ch) 0 $i-1]] \n]
            set body [string range $::buf($ch) $i+4 end]
            set n 0
            set echo ""
            foreach line [lrange $head 1 end] {
                if {[regexp {^([^:]+): *(.*)$} $line -> k v]} {
                    append echo "X-Echo-$k: $v\r\n"
                    if {[string tolower $k] eq "content-length"} {set n $v}
                }
            }
            if {[string length $body] < $n && ![eof $ch]} return
            unset ::buf($ch)
            lassign [split [lindex $head 0]] method path
            set status [expr {[string match /missing* $path] ? "404 Not Found" : "200 OK"}]
            set text [string trim "$method $path $body"]
            puts -nonewline $ch "HTTP/1.1 $status\r\nContent-Type: text/plain\r\n${echo}Content-Length: [string length $text]\r\nConnection: close\r\n\r\n$text"
            close $ch
        }
        # The value of one header of a reply, for both versions of Tcl: Tcl 9.1 gives the names in lower case.
        proc header {token name} {
            dict get [dict map {k v} [http::meta $token] {set k [string tolower $k]; set v}] [string tolower $name]
        }
        set srv [socket -server serve -myaddr 127.0.0.1 0]
        set url http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]
        # A server that never replies.
        set mute [socket -server {apply {{ch addr port} {}}} -myaddr 127.0.0.1 0]
        set slow http://127.0.0.1:[lindex [fconfigure $mute -sockname] 2]
    }
    synopsis {http::SUBCOMMAND ?ARG ...?}
    summary {Sends HTTP requests and reads the replies: the http package 2.10.2.}
    description {
        The http package 2.10.2 of the Tcl library, with `package require http`: a client of HTTP/1.1 on the sockets of ztcl. Each command is a command of the namespace `http`, such as `http::geturl`, and each has its own page.

        `http::geturl` sends a request and gives a token: the name of an array in the namespace `http` with the status, the headers, and the body of the reply. `http::status`, `http::ncode`, `http::code`, `http::meta`, `http::data`, `http::size`, and `http::error` read a token, and `http::cleanup` frees it. With `-command`, the request runs in the event loop, and the command gets the token at the end. `http::config` sets the defaults of each request, such as the proxy and the user agent. `http::formatQuery` and `http::quoteString` encode a query. `http::register` adds a protocol, and `https` URLs use the TLS channels of [ztcl::tls](modules/tls/).

        The package needs the capability `package`. A request also needs `socket` and `channels`, and the network policy of the embedder must allow the address: the default policy allows only the loopback addresses. A request with no `-command` and `http::wait` need the event loop (`event`), and `-channel` with a file needs `file`.

        `package require http 1.0` in a new interpreter gives the old package 1.0 in place of 2.10.2, with the commands `http_get`, `http_config`, `http_formatQuery`, `http_code`, `http_data`, `http_reset`, `http_size`, `http_status`, and `http_wait`.

        The setup of the examples starts a server on the loopback address at `$url`, and one at `$slow` that never replies. The reply of the first one is the method, the path, and the body of the request, with a header `X-Echo-NAME` for each header NAME of the request. A path that starts with `/missing` gives the code 404.
    }
    returns {The result of the command.}
    see {socket package ztcl::tls vwait}
    names {http::config http::geturl http::formatQuery http::quoteString http::reset http::wait http::status http::size http::code http::ncode http::meta http::data http::error http::cleanup http::register http::registerError http::unregister http::metaValue http::responseHeaders http::responseHeaderValue http::requestHeaders http::requestHeaderValue http::responseLine http::responseCode}
    difference {The requests on one persistent socket go one after the other, so `-pipeline` does not change the order on the socket.}
    release {The user agent of `http::config` ends with `Tcl/9.1.0` in Tcl 9.1 and with `Tcl/8.6.16` in Tcl 8.6.}
    example {package require http} 2.10.2 -tcl 9.1
    example {package require http} 2.9.8 -tcl 8.6
    example {
        set t [http::geturl $url/milk]
        set r [list [http::status $t] [http::ncode $t] [http::data $t]]
        http::cleanup $t
        set r
    } {ok 200 {GET /milk}}
    example {http::formatQuery name "a b" x &} {name=a%20b&x=%26}
    error {http::geturl} {wrong # args: should be "http::geturl url ?arg ...?"} {TCL WRONGARGS}

    subcommand geturl {
        synopsis {http::geturl URL ?OPTION VALUE ...?}
        summary {Sends an HTTP request and gives a token for the reply.}
        description {
            Sends a request to URL and gives a token, the name of an array such as `::http::1` with the state of the request. The request is a GET, a POST with `-query` or `-querychannel`, a HEAD with `-validate 1`, or the method of `-method`.

            With no `-command`, `geturl` runs the event loop until the reply ends, and then gives the token. A failure to connect or an error of a `-handler` is an error of `geturl`. A reply with a code such as 404 is no error: read it with `http::ncode`. With `-command`, `geturl` gives the token at once, and the command runs with the token as its argument at the end of the request.

            URL is `http://HOST:PORT/PATH?QUERY` or `https://...`, with the default ports 80 and 443. A URL with no protocol is an `http` URL. A protocol of `http::register` has its own command for the socket. The headers of the reply go in `http::meta`, and the body in `http::data`, as text in the charset of the reply, or as bytes with `-binary 1` or a type that is not text.

            A control character or a space in URL, `-method`, or `-protocol` is an error, also with `-strict 0`. Control characters in the value of a header do not go out.

            A header line of the reply has at most 65,536 bytes, and all headers of one request have at most 1 MiB, with those of 1xx replies. Over a limit, the request ends with the error `header too large`.

            Free the token with `http::cleanup`.
        }
        returns {The token of the request.}
        see {{http cleanup} {http config} {http status} {http data} {http formatQuery}}
        argument URL {
            type URL
            summary {The URL of the request, such as `http://127.0.0.1:8080/path`.}
        }
        example {
            set t [http::geturl $url/milk?x=1]
            list [http::status $t] [http::code $t] [http::data $t]
        } {ok {HTTP/1.1 200 OK} {GET /milk?x=1}}
        example {
            set t [http::geturl $url/missing]
            http::ncode $t
        } 404 -note {A code of an error of HTTP is no error of geturl.}
        example {
            set t [http::geturl 127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/milk]
            http::data $t
        } {GET /milk} -note {A URL with no protocol is an http URL.}
        error {http::geturl ftp://x/} {Unsupported URL type "ftp"} NONE
        error {http::geturl http://127.0.0.1:x/} {Invalid port number: x} NONE
        error {http::geturl http:///} {Missing host part: http:///} NONE
        error {http::geturl $url -bogus 1} {Unknown option -bogus, can be: -binary, -blocksize, -channel, -command, -guesstype, -handler, -headers, -keepalive, -method, -myaddr, -progress, -protocol, -query, -queryblocksize, -querychannel, -queryprogress, -strict, -timeout, -type, -validate} NONE -tcl 9.1
        error {http::geturl $url -bogus 1} {Unknown option -bogus, can be: -binary, -blocksize, -channel, -command, -handler, -headers, -keepalive, -method, -myaddr, -progress, -protocol, -query, -queryblocksize, -querychannel, -queryprogress, -strict, -timeout, -type, -validate} NONE -tcl 8.6
        error {http::geturl $url -type} {Missing value for option -type} NONE
        error {http::geturl http://10.0.0.1/} {couldn't open socket: the network policy does not allow the host "10.0.0.1"} {ZTCL NET DENIED} -note {The default network policy allows only loopback addresses.}
        error {http::geturl} {wrong # args: should be "http::geturl url ?arg ...?"} {TCL WRONGARGS}
        option -query {
            value QUERY
            type string
            summary {Sends a POST request with QUERY as its body.}
            description {The body of the request is QUERY, with the type of `-type`, so the method is POST. Make the text of a form with `http::formatQuery`.}
            example {http::data [http::geturl $url/form -query [http::formatQuery a 1 b 2]]} {POST /form a=1&b=2}
            error {http::geturl $url -query} {Missing value for option -query} NONE
        }
        option -querychannel {
            value CHANNEL
            type {channel name}
            summary {Sends a POST request with the data of a channel as its body.}
            description {The body of the request is the data of CHANNEL from its position to its end. `geturl` reads it in blocks of `-queryblocksize` bytes. The channel must be one where `seek` gives the size, such as a file.}
            example {
                set f [open q.txt w]
                puts -nonewline $f a=1
                close $f
                set f [open q.txt]
                set t [http::geturl $url/form -querychannel $f]
                close $f
                http::data $t
            } {POST /form a=1}
            error {http::geturl $url -querychannel nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL nosuch}
        }
        option -type {
            value MIME
            type {media type}
            default application/x-www-form-urlencoded
            summary {Gives the Content-Type of the body of a POST request.}
            description {The value of the header Content-Type of a request with a body.}
            example {header [http::geturl $url -query hi -type text/plain] X-Echo-Content-Type} text/plain
            example {header [http::geturl $url -query a=1] X-Echo-Content-Type} application/x-www-form-urlencoded
            error {http::geturl $url -type} {Missing value for option -type} NONE
        }
        option -method {
            value METHOD
            type string
            summary {Gives the method of the request, such as PUT or DELETE.}
            description {The method of the request in place of GET, POST, or HEAD. An empty METHOD keeps the method of the other options.}
            example {http::data [http::geturl $url/note -method PUT -query x]} {PUT /note x}
            example {http::data [http::geturl $url/note -method DELETE]} {DELETE /note}
            example {http::data [http::geturl $url/note -method ""]} {GET /note}
            error {http::geturl $url -method} {Missing value for option -method} NONE
        }
        option -validate {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, sends a HEAD request.}
            description {A HEAD request gives the status and the headers of the reply with no body, so `http::data` is empty.}
            example {
                set t [http::geturl $url/milk -validate 1]
                list [http::ncode $t] [http::data $t]
            } {200 {}}
            error {http::geturl $url -validate x} {Bad value for -validate (x), must be boolean} NONE
        }
        option -headers {
            value LIST
            type {list of names and values}
            summary {Adds headers to the request.}
            description {LIST has a name of a header and its value for each header, such as `{Authorization {Bearer abc}}`. The headers go after the headers of the package.}
            example {header [http::geturl $url -headers {X-Note hi}] X-Echo-X-Note} hi
            error {http::geturl $url -headers {a}} {Bad value for -headers (a), number of list elements must be even} NONE
        }
        option -command {
            value SCRIPT
            type {command prefix}
            summary {Runs the request in the background and calls SCRIPT with the token at its end.}
            description {`geturl` gives the token at once, and the request runs in the event loop. At the end of the request, its success, its failure, or a `http::reset`, SCRIPT runs with the token as one more argument. Wait for it with `vwait` or `http::wait`. Until the end, `http::status` gives an empty string.}
            example {
                set t [http::geturl $url/milk -command {apply {{t} {set ::done [http::status $t]}}}]
                set before [http::status $t]
                vwait ::done
                list $before $::done [http::data $t]
            } {{} ok {GET /milk}}
            error {http::geturl $url -command} {Missing value for option -command} NONE
        }
        option -timeout {
            value MS
            type {integer, 0 or more}
            default 0
            summary {Ends the request after MS milliseconds with the status timeout.}
            description {A request that does not end in MS milliseconds ends with the status `timeout`, and with no error. 0 is no limit.}
            example {http::status [http::geturl $slow -timeout 100]} timeout
            error {http::geturl $url -timeout x} {Bad value for -timeout (x), must be integer} NONE
        }
        option -binary {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, keeps the body as bytes.}
            description {With `-binary 1` the body is the bytes of the reply, with no change of the charset and no change of the line ends. With `-binary 0` a body of a text type goes through the encoding of its charset.}
            example {http::data [http::geturl $url/milk -binary 1]} {GET /milk}
            error {http::geturl $url -binary x} {Bad value for -binary (x), must be boolean} NONE
        }
        option -blocksize {
            value N
            type {integer, 0 or more}
            default 8192
            summary {Reads the body in blocks of at most N bytes.}
            description {The size of each read of the body from the socket. It changes the count of the calls of `-progress` and `-handler`, and not the body.}
            example {http::data [http::geturl $url/milk -blocksize 2]} {GET /milk}
            error {http::geturl $url -blocksize x} {Bad value for -blocksize (x), must be integer} NONE
        }
        option -channel {
            value CHANNEL
            type {channel name}
            summary {Writes the body to a channel in place of the token.}
            description {The body of the reply goes to CHANNEL, so `http::data` is empty and `http::size` is the count of bytes. A binary body sets CHANNEL to `-translation binary`, so its bytes reach the file as they came, also on Windows, where a file writes crlf by default.}
            example {
                set f [open body.txt w]
                set t [http::geturl $url/milk -channel $f]
                close $f
                set f [open body.txt]
                set text [read $f]
                close $f
                list [http::data $t] [http::size $t] $text
            } {{} 9 {GET /milk}}
            error {http::geturl $url -channel nosuch} {can not find channel named "nosuch"} NONE
        }
        option -handler {
            value SCRIPT
            type {command prefix}
            summary {Calls SCRIPT to read the body from the socket.}
            description {For each block of the body, SCRIPT runs with the socket and the token as two more arguments. It reads from the socket and gives the count of bytes that it read. The body does not go to the token, and an error of SCRIPT is an error of the request.}
            example {
                http::geturl $url/milk -handler {apply {{s t} {set d [read $s]; append ::got $d; string length $d}}}
                set ::got
            } {GET /milk}
            error {http::geturl $url -handler {apply {{s t} {error boom}}}} boom NONE
        }
        option -progress {
            value SCRIPT
            type {command prefix}
            summary {Calls SCRIPT after each block of the body.}
            description {After each block of the body, SCRIPT runs with the token, the size of the body from the header Content-Length (0 with no such header), and the count of bytes that came.}
            example {
                http::geturl $url/milk -progress {apply {{t total now} {lappend ::seen $total $now}}}
                set ::seen
            } {9 9}
            error {http::geturl $url -progress} {Missing value for option -progress} NONE
        }
        option -keepalive {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, keeps the socket open for the next request to the same host and port.}
            description {A request with `-keepalive 1` uses one persistent socket for each host and port, and the next request with `-keepalive 1` to them uses it again. When the socket is busy, a request waits for the reply before it. A server can still close the socket, as the server of the examples does. With `-protocol 1.0` the option has no effect.}
            example {http::data [http::geturl $url/a -keepalive 1]} {GET /a}
            error {http::geturl $url -keepalive x} {Bad value for -keepalive (x), must be boolean} NONE
        }
        option -protocol {
            value VERSION
            type {1.0 or 1.1}
            default 1.1
            summary {Gives the version of HTTP of the request.}
            description {The version in the request line, `1.1` or `1.0`. A request of HTTP 1.0 has no persistent socket.}
            example {http::data [http::geturl $url/a -protocol 1.0]} {GET /a}
            error {http::geturl $url -protocol} {Missing value for option -protocol} NONE
        }
        option -myaddr {
            value ADDRESS
            type {host address}
            summary {Gives the local address of the socket.}
            description {The socket of the request binds to ADDRESS on this host, as `socket -myaddr` does.}
            example {http::data [http::geturl $url/a -myaddr 127.0.0.1]} {GET /a}
            error {http::geturl $url -myaddr} {Missing value for option -myaddr} NONE
        }
        option -strict {
            value BOOLEAN
            type boolean
            default 1
            summary {With a true value, rejects a URL with characters that a URL cannot have.}
            description {With `-strict 1`, a URL with a character such as a space in its path is an error. As in Tcl, a letter or a digit outside ASCII is allowed, and it goes out as one byte of ISO 8859-1, or as `?` when it has no such byte: `http::quoteString` gives the UTF-8 form. With `-strict 0` each character but a space and a control character is allowed.}
            example {http::data [http::geturl $url/a -strict 0]} {GET /a}
            error {http::geturl $url -strict x} {Bad value for -strict (x), must be boolean} NONE
        }
        option -queryblocksize {
            value N
            type {integer, 0 or more}
            default 8192
            summary {Writes the body of a POST in blocks of at most N bytes.}
            description {The size of each write of the body of the request. It changes the count of the calls of `-queryprogress`, and not the body.}
            example {http::data [http::geturl $url/a -query abcdef -queryblocksize 2]} {POST /a abcdef}
            error {http::geturl $url -queryblocksize x} {Bad value for -queryblocksize (x), must be integer} NONE
        }
        option -queryprogress {
            value SCRIPT
            type {command prefix}
            summary {Calls SCRIPT after each block of the body of a POST.}
            description {After each write of a block of the body of the request, SCRIPT runs with the token, the size of the body, and the count of bytes that went out.}
            example {
                http::geturl $url/a -query abcdefgh -queryblocksize 3 -queryprogress {apply {{t total now} {lappend ::sent $now}}}
                set ::sent
            } {3 6 8}
            error {http::geturl $url -queryprogress} {Missing value for option -queryprogress} NONE
        }
        option -guesstype {
            value BOOLEAN
            type boolean
            default 0
            summary {Asks for a guess of the type of the body.}
            tcl 9.1
            description {The option is accepted for code of Tcl 9.1. ztcl does not guess a type, so `-binary` and the header Content-Type decide how the body is read.}
            example {http::data [http::geturl $url/a -guesstype 1]} {GET /a} -tcl 9.1
            error {http::geturl $url/a -guesstype x} {Bad value for -guesstype (x), must be boolean} NONE -tcl 9.1
        }
    }

    subcommand config {
        synopsis {http::config}
        synopsis {http::config OPTION}
        synopsis {http::config OPTION VALUE ?OPTION VALUE ...?}
        summary {Reads or sets the defaults of each request.}
        description {
            With no argument, gives a list of each option and its value. With one OPTION, gives its value. With pairs of options and values, sets them and gives an empty string. A change goes to each later request.
        }
        returns {A list of options and values, the value of one option, or an empty string.}
        see {{http geturl}}
        example {lsort [dict keys [http::config]]} {-accept -cookiejar -pipeline -postfresh -proxyauth -proxyfilter -proxyhost -proxynot -proxyport -repost -threadlevel -urlencoding -useragent -zip} -tcl 9.1
        example {lsort [dict keys [http::config]]} {-accept -pipeline -postfresh -proxyfilter -proxyhost -proxyport -repost -urlencoding -useragent -zip} -tcl 8.6
        example {http::config -accept} */*
        example {http::config -accept text/plain} {}
        error {http::config -bogus 1} {Unknown option -bogus, must be: -accept, -cookiejar, -pipeline, -postfresh, -proxyauth, -proxyfilter, -proxyhost, -proxynot, -proxyport, -repost, -threadlevel, -urlencoding, -useragent, -zip} NONE -tcl 9.1
        error {http::config -bogus 1} {Unknown option -bogus, must be: -accept, -pipeline, -postfresh, -proxyfilter, -proxyhost, -proxyport, -repost, -urlencoding, -useragent, -zip} NONE -tcl 8.6
        error {http::config -useragent a b} {Unknown option b, must be: -accept, -cookiejar, -pipeline, -postfresh, -proxyauth, -proxyfilter, -proxyhost, -proxynot, -proxyport, -repost, -threadlevel, -urlencoding, -useragent, -zip} NONE -tcl 9.1
        error {http::config -useragent a b} {Unknown option b, must be: -accept, -pipeline, -postfresh, -proxyfilter, -proxyhost, -proxyport, -repost, -urlencoding, -useragent, -zip} NONE -tcl 8.6
        option -accept {
            value TYPES
            type {media types}
            default */*
            summary {Gives the header Accept of each request.}
            description {The media types that the client accepts, as the value of the header Accept.}
            example {
                http::config -accept text/plain
                header [http::geturl $url] X-Echo-Accept
            } text/plain
            noerrors {Each text is a value of the header.}
        }
        option -useragent {
            value TEXT
            type string
            summary {Gives the header User-Agent of each request.}
            description {The default names the system of `tcl_platform`, the version of the package, and the release of Tcl, such as `Mozilla/5.0 (X11; Linux x86_64) http/2.10.2 Tcl/9.1.0`.}
            example {regexp {^Mozilla/5\.0 \(.*\) http/2\.10\.2 Tcl/9\.1\.0$} [http::config -useragent]} 1 -tcl 9.1
            example {regexp {^Mozilla/5\.0 \(.*\) http/2\.9\.8 Tcl/8\.6\.16$} [http::config -useragent]} 1 -tcl 8.6
            example {
                http::config -useragent jot/1.0
                header [http::geturl $url] X-Echo-User-Agent
            } jot/1.0
            noerrors {Each text is a value of the header.}
        }
        option -proxyhost {
            value HOST
            type {host name or address}
            summary {Sends each request through a proxy at HOST.}
            description {With a HOST, each request goes to the proxy at HOST and `-proxyport`, with the full URL in its request line. An empty HOST (the default) sends each request to its own host.

An `https` request asks the proxy for a tunnel with `CONNECT HOST:PORT` and starts TLS with the server inside it. The proxy sees the name and the port of the server, the user agent, and its own credentials, and no part of the request. The certificate check uses the name of the server. An answer of the proxy other than 2xx is an error of the request, with the line of the proxy in its message, such as `the proxy refused the connection to a.example:443: HTTP/1.1 407 Proxy Authentication Required`. A `Proxy-Authorization` in `-headers` goes to the proxy only.

A protocol of `http::register` has a tunnel only with `endToEndProxy`. With no tunnel, its channel ends at the proxy, which can read the request.}
            example {
                http::config -proxyhost 127.0.0.1 -proxyport [lindex [fconfigure $srv -sockname] 2]
                http::data [http::geturl http://example.invalid/milk]
            } {GET http://example.invalid/milk} -note {The server of the examples is the proxy.}
            noerrors {The host goes to the socket at the first request.}
        }
        option -proxyport {
            value PORT
            type {port number}
            summary {Gives the port of the proxy.}
            description {The port of the proxy of `-proxyhost`.}
            example {
                http::config -proxyport 3128
                http::config -proxyport
            } 3128
            noerrors {The port goes to the socket at the first request.}
        }
        option -proxyfilter {
            value COMMAND
            type {command prefix}
            default http::ProxyRequired
            summary {Gives the command that picks the proxy of each host.}
            description {COMMAND runs with the host of each request, and gives a list of the host and the port of the proxy, or an empty list for no proxy. The default gives `-proxyhost` and `-proxyport` when `-proxyhost` is not empty.}
            example {
                http::config -proxyfilter [list apply {{port host} {list 127.0.0.1 $port}} [lindex [fconfigure $srv -sockname] 2]]
                http::data [http::geturl http://example.invalid/milk]
            } {GET http://example.invalid/milk}
            noerrors {The command runs at the first request.}
        }
        option -urlencoding {
            value ENCODING
            type {encoding name}
            default utf-8
            summary {Gives the encoding of the characters of `http::formatQuery` and `http::quoteString`.}
            description {Each character of a query becomes the bytes of ENCODING, and each byte that is not a letter, a digit, or one of `-._~` becomes `%XX`. `config` does not check the name: an unknown encoding is an error of the next `formatQuery`.}
            example {http::formatQuery a é} a=%C3%A9 -note {With the default utf-8.}
            example {
                http::config -urlencoding iso8859-1
                http::formatQuery a é
            } a=%E9
            noerrors {The name of the encoding is checked at the next use.}
        }
        option -zip {
            value BOOLEAN
            type boolean
            default 1
            summary {Asks for a compressed body when the zlib command exists.}
            description {With `-zip 1`, a request asks for gzip, deflate, and compress, and `http::data` gives the decoded body. With `-zip 0`, it asks for `identity`.}
            example {header [http::geturl $url] X-Echo-Accept-Encoding} gzip,deflate -tcl 9.1
            example {header [http::geturl $url] X-Echo-Accept-Encoding} gzip,deflate,compress -tcl 8.6
            error {http::config -zip x} {Option -zip must be a boolean, got "x"} NONE
        }
        option -pipeline {
            value BOOLEAN
            type boolean
            default 1
            summary {Allows more than one request on a persistent socket at a time.}
            description {In ztcl the requests on one persistent socket go one after the other, so the option has no effect on the order.}
            example {
                http::config -pipeline 0
                http::config -pipeline
            } 0
            error {http::config -pipeline x} {Option -pipeline must be a boolean, got "x"} NONE
        }
        option -postfresh {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, sends each POST on a new socket.}
            description {A POST request with `-keepalive 1` opens a new socket in place of a persistent one.}
            example {
                http::config -postfresh 1
                http::config -postfresh
            } 1
            error {http::config -postfresh x} {Option -postfresh must be a boolean, got "x"} NONE
        }
        option -repost {
            value BOOLEAN
            type boolean
            default 0
            summary {With a true value, sends a POST again when a persistent socket closes before the reply.}
            description {When the server closes a persistent socket before the reply to a POST, the package sends the POST again on a new socket only with `-repost 1`.}
            example {
                http::config -repost 1
                http::config -repost
            } 1
            error {http::config -repost x} {Option -repost must be a boolean, got "x"} NONE
        }
        option -cookiejar {
            value COMMAND
            type {command prefix}
            default {{}}
            summary {Names a cookie jar.}
            tcl 9.1
            description {The package keeps the value for code that reads it. ztcl has no cookie jar, so a request sends and stores no cookies.}
            noerrors {Each value is accepted: `http::config` does not check it.}
            example {http::config -cookiejar} {} -tcl 9.1
        }
        option -proxyauth {
            value TEXT
            type string
            default {{}}
            summary {Gives the header Proxy-Authorization of a request that goes through a proxy.}
            tcl 9.1
            description {When a request uses a proxy and TEXT is not empty, the request has the header `Proxy-Authorization: TEXT`. A request with no proxy does not send it.}
            noerrors {Each value is accepted: `http::config` does not check it.}
            example {http::config -proxyauth {Basic abc}
http::config -proxyauth} {Basic abc} -tcl 9.1
        }
        option -proxynot {
            value LIST
            type list
            default {{}}
            summary {Lists the host patterns that go with no proxy.}
            tcl 9.1
            description {The default `-proxyfilter` gives no proxy for a host that matches a pattern of LIST, with `string match -nocase`.}
            noerrors {Each value is accepted: `http::config` does not check it.}
            example {http::config -proxynot {*.example}
http::config -proxynot} {*.example} -tcl 9.1
        }
        option -threadlevel {
            value LEVEL
            type integer
            default 0
            summary {Sets the use of threads.}
            tcl 9.1
            description {The package keeps the value. ztcl does not use a thread for a request, so the value has no effect.}
            example {http::config -threadlevel} 0 -tcl 9.1
            error {http::config -threadlevel 3} {Option -threadlevel must be 0, 1 or 2} NONE -tcl 9.1
        }
    }

    subcommand formatQuery {
        synopsis {http::formatQuery ?KEY VALUE ...?}
        summary {Encodes pairs of keys and values as the text of a form.}
        description {
            Gives `KEY=VALUE` for each pair, joined with `&`, with each key and each value encoded as `http::quoteString` does: each character becomes the bytes of the `-urlencoding` of `http::config`, and each byte that is not a letter, a digit, or one of `-._~` becomes `%XX`. A space becomes `%20`. No argument gives an empty string.
        }
        returns {The query text.}
        see {{http quoteString} {http geturl}}
        argument KEY {
            type string
            optional
            repeats
            summary {A key, followed by its VALUE.}
        }
        example {http::formatQuery name "a b" x &} {name=a%20b&x=%26}
        example {http::formatQuery city Zürich} city=Z%C3%BCrich
        example {http::formatQuery "a~b-c_d.e" "!*'()"} {a~b-c_d.e=%21%2A%27%28%29}
        example {http::formatQuery} {}
        error {http::formatQuery a} {Incorrect number of arguments, must be an even number.} NONE
    }

    subcommand quoteString {
        synopsis {http::quoteString STRING}
        summary {Encodes a string for a URL or a query.}
        description {
            Gives STRING with each character as the bytes of the `-urlencoding` of `http::config`, and each byte that is not a letter, a digit, or one of `-._~` as `%XX`. A `/` and a space are encoded too.
        }
        returns {The encoded string.}
        see {{http formatQuery}}
        argument STRING {
            type string
            summary {The text to encode.}
        }
        example {http::quoteString "a b/é"} {a%20b%2F%C3%A9}
        example {http::quoteString abc} abc
        error {http::quoteString} {wrong # args: should be "http::quoteString string"} {TCL WRONGARGS}
    }

    subcommand status {
        synopsis {http::status TOKEN}
        summary {Gives the status of a request.}
        description {
            Gives `ok` for a request that ended with a reply, `eof` when the server closed the socket with no reply or before the end of the reply, `error` for a failure, `timeout` for the end of `-timeout`, and `reset` or the reason of `http::reset`. A request with `-command` that has not ended gives an empty string. An unknown token gives `error`.

            With `eof`, `http::data` gives the part of the body that came. A cut chunked body and a cut compressed body give `error`.
        }
        returns {The status of the request.}
        see {{http ncode} {http error} {http wait}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::status [http::geturl $url]} ok
        example {http::status [http::geturl $slow -timeout 100]} timeout
        example {http::status nosuch} error
        error {http::status} {wrong # args: should be "http::status token"} {TCL WRONGARGS}
    }

    subcommand ncode {
        synopsis {http::ncode TOKEN}
        summary {Gives the numeric code of the reply, such as 200 or 404.}
        description {Gives the three digits of the status line of the reply. A status line with no code of three digits gives the whole line.}
        returns {The code of the reply.}
        see {{http code} {http status}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::ncode [http::geturl $url]} 200
        example {http::ncode [http::geturl $url/missing]} 404
        error {http::ncode nosuch} {can't read "state(http)": no such variable} {TCL LOOKUP VARNAME}
        error {http::ncode} {wrong # args: should be "http::ncode token"} {TCL WRONGARGS}
    }

    subcommand code {
        synopsis {http::code TOKEN}
        summary {Gives the status line of the reply.}
        description {Gives the first line of the reply, such as `HTTP/1.1 200 OK`. A request with no reply, such as one that ended with `-timeout`, gives an empty string.}
        returns {The status line.}
        see {{http ncode}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::code [http::geturl $url/missing]} {HTTP/1.1 404 Not Found}
        example {http::code [http::geturl $slow -timeout 100]} {}
        error {http::code nosuch} {can't read "state(http)": no such variable} {TCL LOOKUP VARNAME}
        error {http::code} {wrong # args: should be "http::code token"} {TCL WRONGARGS}
    }

    subcommand data {
        synopsis {http::data TOKEN}
        summary {Gives the body of the reply.}
        description {Gives the body of the reply, as text in the charset of the reply, or as bytes with `-binary 1`. A request with `-channel`, `-handler`, or `-validate 1` gives an empty string.}
        returns {The body of the reply.}
        see {{http meta} {http size}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::data [http::geturl $url/milk]} {GET /milk}
        example {http::data [http::geturl $url/milk -validate 1]} {}
        error {http::data nosuch} {can't read "state(body)": no such variable} {TCL LOOKUP VARNAME}
        error {http::data} {wrong # args: should be "http::data token"} {TCL WRONGARGS}
    }

    subcommand meta {
        synopsis {http::meta TOKEN}
        summary {Gives the headers of the reply as a dictionary.}
        description {Gives a list of the name and the value of each header of the reply, in the order of the reply, with the names as the server wrote them. Read one header with `dict get`.}
        returns {A list of names and values.}
        see {{http data} {http ncode}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {dict get [http::meta [http::geturl $url]] content-type} text/plain -tcl 9.1
        example {dict get [http::meta [http::geturl $url]] content-length} 5 -tcl 9.1
        example {dict get [http::meta [http::geturl $url]] Content-Type} text/plain -tcl 8.6
        example {dict get [http::meta [http::geturl $url]] Content-Length} 5 -tcl 8.6
        error {http::meta nosuch} {can't read "state(meta)": no such variable} {TCL LOOKUP VARNAME}
        error {http::meta} {wrong # args: should be "http::meta token ?arg ...?"} {TCL WRONGARGS} -tcl 9.1
        error {http::meta} {wrong # args: should be "http::meta token"} {TCL WRONGARGS} -tcl 8.6
    }

    subcommand metaValue {
        synopsis {http::metaValue TOKEN HEADER}
        summary {Gives the value of one header of the reply.}
        description {Gives the values of the header HEADER of the reply, in the order of the reply, joined with a comma and a space. The name has any case. A header that the reply does not have gives an empty string. The command is in Tcl 9.1 only.}
        returns {A string.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::metaValue [http::geturl $url] Content-Type} text/plain
        error {http::metaValue} {wrong # args: should be "http::metaValue token header"} {TCL WRONGARGS}
    }

    subcommand responseHeaders {
        synopsis {http::responseHeaders TOKEN ?HEADER?}
        summary {Gives the headers of the reply.}
        description {With no HEADER, gives each header of the reply as a list of names and values. With HEADER, gives only the pairs of that header. Names of headers are in lower case. The command is in Tcl 9.1 only.}
        returns {A list of names and values.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {dict get [http::responseHeaders [http::geturl $url]] content-type} text/plain
        example {http::responseHeaders [http::geturl $url] CONTENT-TYPE} {content-type text/plain}
        error {http::responseHeaders} {wrong # args: should be "http::responseHeaders token ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand responseHeaderValue {
        synopsis {http::responseHeaderValue TOKEN HEADER}
        summary {Gives the value of one header of the reply.}
        description {The same as `http::metaValue`.}
        returns {A string.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::responseHeaderValue [http::geturl $url] content-length} 5
        error {http::responseHeaderValue} {wrong # args: should be "http::responseHeaderValue token header"} {TCL WRONGARGS}
    }

    subcommand requestHeaders {
        synopsis {http::requestHeaders TOKEN ?HEADER?}
        summary {Gives the headers that the request sent.}
        description {With no HEADER, gives each header of the request as a list of names and values, with the names in lower case. With HEADER, gives only the pairs of that header. The command is in Tcl 9.1 only.}
        returns {A list of names and values.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {dict get [http::requestHeaders [http::geturl $url -headers {X-Note hi}]] x-note} hi
        error {http::requestHeaders} {wrong # args: should be "http::requestHeaders token ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand requestHeaderValue {
        synopsis {http::requestHeaderValue TOKEN HEADER}
        summary {Gives the value of one header of the request.}
        description {Gives the values of the header HEADER that the request sent, joined with a comma and a space. The name has any case. The command is in Tcl 9.1 only.}
        returns {A string.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::requestHeaderValue [http::geturl $url -headers {X-Note hi}] X-NOTE} hi
        error {http::requestHeaderValue} {wrong # args: should be "http::requestHeaderValue token header"} {TCL WRONGARGS}
    }

    subcommand responseLine {
        synopsis {http::responseLine TOKEN}
        summary {Gives the status line of the reply.}
        description {The same as `http::code`: the line with the version, the code, and the text, such as `HTTP/1.1 200 OK`. The command is in Tcl 9.1 only.}
        returns {A string.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::responseLine [http::geturl $url]} {HTTP/1.1 200 OK}
        error {http::responseLine} {wrong # args: should be "http::responseLine token"} {TCL WRONGARGS}
    }

    subcommand responseCode {
        synopsis {http::responseCode TOKEN}
        summary {Gives the numeric code of the reply.}
        description {The same as `http::ncode`. The command is in Tcl 9.1 only.}
        returns {An integer.}
        see {{http meta} {http geturl}}
        tcl 9.1
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::responseCode [http::geturl $url]} 200
        error {http::responseCode} {wrong # args: should be "http::responseCode token"} {TCL WRONGARGS}
    }

    subcommand size {
        synopsis {http::size TOKEN}
        summary {Gives the count of bytes of the body that came.}
        description {Gives the count of bytes of the body that the client read, also with `-channel`. During a request with `-command` it grows with each block.}
        returns {A non-negative integer.}
        see {{http data}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {http::size [http::geturl $url/milk]} 9
        error {http::size nosuch} {can't read "state(currentsize)": no such variable} {TCL LOOKUP VARNAME}
        error {http::size} {wrong # args: should be "http::size token"} {TCL WRONGARGS}
    }

    subcommand error {
        synopsis {http::error TOKEN}
        summary {Gives the error of a failed request.}
        description {Gives the error of a request with the status `error`: a list of the message, the stack, and the code of the error. Each other request, and an unknown token, gives an empty string. A request with no `-command` gives its error to `geturl` in place of the token.}
        returns {The error, or an empty string.}
        see {{http status}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {
            set t [http::geturl $url -handler {apply {{s t} {error boom}}} -command {apply {{t} {set ::done 1}}}]
            vwait ::done
            list [http::status $t] [lindex [http::error $t] 0]
        } {error boom}
        example {http::error [http::geturl $url]} {}
        error {http::error} {wrong # args: should be "http::error token"} {TCL WRONGARGS}
    }

    subcommand wait {
        synopsis {http::wait TOKEN}
        summary {Waits for the end of a request and gives its status.}
        description {Runs the event loop until the request of TOKEN ends, and gives its status. A request that has ended gives its status at once. The command needs the capability `event`.}
        returns {The status of the request.}
        see {{http status} vwait}
        argument TOKEN {
            type token
            summary {A token of `http::geturl` with `-command`.}
        }
        example {
            set t [http::geturl $url -command {apply {{t} {}}}]
            list [http::wait $t] [http::data $t]
        } {ok {GET /}}
        error {http::wait} {wrong # args: should be "http::wait token"} {TCL WRONGARGS}
    }

    subcommand reset {
        synopsis {http::reset TOKEN ?WHY?}
        summary {Stops a request that has not ended.}
        description {Stops the request of TOKEN, closes its socket, sets its status to WHY, and runs its `-command`. A request that has ended, and an unknown token, do not change.}
        returns {An empty string.}
        see {{http cleanup} {http status}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl` with `-command`.}
        }
        argument WHY {
            type string
            default reset
            optional
            summary {The status of the request after the reset.}
        }
        example {
            set t [http::geturl $slow -command {apply {{t} {}}}]
            http::reset $t
            http::status $t
        } reset
        example {
            set t [http::geturl $slow -command {apply {{t} {set ::called 1}}}]
            http::reset $t stopped
            list [http::status $t] $::called
        } {stopped 1}
        error {http::reset} {wrong # args: should be "http::reset token ?why?"} {TCL WRONGARGS}
    }

    subcommand cleanup {
        synopsis {http::cleanup TOKEN}
        summary {Frees the state of a request.}
        description {Removes the array of TOKEN. A request that has not ended is reset first. An unknown token is no error. After it, the token is not valid.}
        returns {An empty string.}
        see {{http geturl} {http reset}}
        argument TOKEN {
            type token
            summary {A token of `http::geturl`.}
        }
        example {
            set t [http::geturl $url]
            http::cleanup $t
            info exists $t
        } 0
        example {http::cleanup nosuch} {}
        error {http::cleanup} {wrong # args: should be "http::cleanup token"} {TCL WRONGARGS}
    }

    subcommand register {
        synopsis {http::register PROTOCOL PORT COMMAND ?VARIABLE? ?THREAD? ?TUNNEL?}
        summary {Adds a protocol of URLs with its default port and the command that opens its socket.}
        description {
            Makes `geturl` accept URLs of PROTOCOL, in any case. PORT is the port of a URL with no port. COMMAND opens the channel: it runs with the words of `socket` (`?-myaddr ADDRESS? ?-async? HOST PORT`) and gives a channel. Each URL of `http` runs `::socket`, and each URL of `https` runs a command that opens a TLS channel of `ztcl::tls`. A second `register` of a protocol replaces the first.

            The arguments VARIABLE, THREAD, and TUNNEL are in Tcl 9.1 only. With TUNNEL 1, a request through a proxy asks it for a tunnel to the server with `CONNECT`. Then `geturl` sets VARIABLE to a command that gives the socket of the tunnel, runs COMMAND with the host and the port of the server, and sets VARIABLE back. COMMAND must open its socket with the command in VARIABLE, as `tls::socket` does: `http::register https 443 ::tls::socket ::tls::socketCmd 0 1`. The protocol `https` of the start has a tunnel in Tcl 8.6 too.
        }
        returns {A list of PORT and COMMAND, and in Tcl 9.1 of VARIABLE, THREAD, and TUNNEL too.}
        see {{http unregister} socket}
        argument PROTOCOL {
            type string
            summary {The protocol name of the URLs, such as `https`.}
        }
        argument PORT {
            type {port number}
            summary {The port of a URL with no port.}
        }
        argument COMMAND {
            type {command prefix}
            summary {The command that opens the channel of a request.}
        }
        argument VARIABLE {
            type {variable name}
            optional
            default {{}}
            summary {The global name of the variable with the socket command of COMMAND.}
        }
        argument THREAD {
            type boolean
            optional
            default 0
            summary {Accepted for code of Tcl 9.1: ztcl opens each socket in the thread of the script.}
        }
        argument TUNNEL {
            type boolean
            optional
            default 0
            summary {Makes a request through a proxy use a tunnel to the server.}
        }
        example {http::register myp 8080 ::socket} {8080 ::socket {} 0 0} -tcl 9.1
        example {http::register myp 8080 ::socket} {8080 ::socket} -tcl 8.6
        example {
            http::register myp 80 ::socket
            http::data [http::geturl myp://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]/a]
        } {GET /a}
        error {http::register a} {wrong # args: should be "http::register proto port command ?socketCmdVarName? ?useSockThread? ?endToEndProxy?"} {TCL WRONGARGS} -tcl 9.1
        error {http::register a} {wrong # args: should be "http::register proto port command"} {TCL WRONGARGS} -tcl 8.6
        error {http::register a 1 b v 0 maybe} {expected boolean value but got "maybe"} NONE -tcl 9.1
        error {http::register a 1 b {} 0 1} {endToEndProxy needs a socketCmdVarName} NONE -tcl 9.1
    }

    subcommand unregister {
        synopsis {http::unregister PROTOCOL}
        summary {Removes a protocol of URLs.}
        description {Removes PROTOCOL, in any case, so `geturl` gives an error for its URLs.}
        returns {The list that `http::register` gave for the protocol.}
        see {{http register}}
        argument PROTOCOL {
            type string
            summary {A protocol of `http::register`.}
        }
        example {
            http::register myp 8080 ::socket
            http::unregister MYP
        } {8080 ::socket {} 0 0} -tcl 9.1
        example {
            http::register myp 8080 ::socket
            http::unregister MYP
        } {8080 ::socket} -tcl 8.6
        error {http::unregister nope} {unsupported url type "nope"} NONE
        error {http::unregister} {wrong # args: should be "http::unregister proto"} {TCL WRONGARGS}
    }

    subcommand registerError {
        synopsis {http::registerError SOCKET ?MESSAGE?}
        summary {Keeps or gives an error message for a socket.}
        description {With MESSAGE, keeps MESSAGE for SOCKET and gives it. With no MESSAGE, gives the message of SOCKET, or an empty string. The command of a protocol of `http::register` uses it to give the reason that it could not open a channel.}
        returns {The message of the socket, or an empty string.}
        see {{http register}}
        argument SOCKET {
            type {channel name}
            summary {The name of a socket.}
        }
        argument MESSAGE {
            type string
            optional
            summary {The message to keep.}
        }
        example {http::registerError sock7 {no route}} {no route}
        example {
            http::registerError sock8 refused
            http::registerError sock8
        } refused
        example {http::registerError sock9} {}
        error {http::registerError} {wrong # args: should be "http::registerError sock ?arg ...?"} {TCL WRONGARGS}
        error {http::registerError s a b} {wrong # args: should be "http::registerError sock ?message?"} NONE
    }
}
