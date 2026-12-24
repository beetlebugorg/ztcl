- **`http` with `-keepalive 1` serves each request of a queue.** A new request could open the persistent socket while the next request of the queue was about to open it. That request closed the socket, and the new one never ended. A request of the queue that ended early, by `http::reset` or `-timeout`, stopped the ones behind it.
<!-- area: Modules -->
