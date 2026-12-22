- **A waiting `http` request keeps the `-proxyauth` of its proxy.** With `-command` or in the queue of `-keepalive 1`, a request read `-proxyauth` when it went out. After an `http::config` for another proxy, the first proxy got the credentials of the second one.
<!-- area: Modules -->
