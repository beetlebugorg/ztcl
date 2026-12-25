<!-- area: Fixes -->
- **`ztcl::tls socket` takes `-async`**: a program with `http::register https 443 {ztcl::tls socket}` failed with `wrong # args` for each request with `-timeout`, because `http::geturl` gives `-async` to that command. The flag has no effect.
