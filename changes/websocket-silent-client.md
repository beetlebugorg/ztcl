- **A silent client of `ztcl::websocket server` does not hold the script.** The server waited for the request in a nested event loop, so a `vwait` of the script could not end for up to `-timeout`, 10 s by default. The handshake now runs from the events of its socket.
<!-- area: Modules -->
