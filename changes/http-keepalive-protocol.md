- **`http` with `-keepalive 1` keeps the sockets of each protocol apart.** A request for `https://HOST:PORT` took the open socket of `http://HOST:PORT`, and then went out with no TLS.
<!-- area: Modules -->
