- **`http` closes the socket of a request with a body shorter than its `Content-Length`.** With a `Content-Length` in `-headers`, a shorter `-querychannel` or `-query` left the server waiting, and with `-keepalive 1` the next request went out as the rest of that body. A longer `-query` now stops at the length.
<!-- area: Modules -->
