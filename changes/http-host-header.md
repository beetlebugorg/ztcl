- **`http::geturl -headers {Host NAME}` sends one `Host` header.** It sent the default one too, and a server must answer such a request with 400. A `Proxy-Authorization` in `-headers` also takes the place of the one from `-proxyauth`.
<!-- area: Modules -->
