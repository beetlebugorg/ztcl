- **`http` with `-keepalive 1` tests the open socket before each request.** Bytes that the server sent between two requests became the reply of the next one when the event loop did not run between them. Such a socket, and one that the server closed, now gives way to a new socket. The test also sees the decoded bytes of a TLS channel.
<!-- area: Modules -->
