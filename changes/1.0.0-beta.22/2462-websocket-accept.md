- **`ztcl::websocket accept SOCK HEADERS` takes over a socket that an HTTP server of the script accepted** (#2462): the server reads the request, routes the path, and gives the socket and the headers of a WebSocket request to `accept`, which answers `101` and gives the token. The HTTP server and the WebSocket share one port.
<!-- area: Modules -->
