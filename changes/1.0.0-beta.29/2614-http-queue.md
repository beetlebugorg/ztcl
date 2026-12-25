<!-- area: Modules -->
- **A request of `http` with `-keepalive` is never lost in the queue** (#2614): when the server closed the persistent socket and requests waited, a new request from a `-command` callback opened a second socket. One request then never went out, and with no `-timeout` it waited forever. A reset of the request whose turn it was stopped the whole queue.
- **The requests that wait do not go out after a request that failed** (#2614): they end with the status `eof`, as the manual page of `http` says and as in Tcl. After `http::reset` they still go out.
- **`http::Log` gets each step of a request** (#2611): a program can replace the empty command to see them, with the marks that the tests of Tcl read.
- **`http::init` closes the persistent sockets that no request uses** (#2614), as in Tcl. Before, a later request could get a socket that the server had closed, and had to try again.
