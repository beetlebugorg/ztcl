- **`http` gives no error for a reply with a `Content-Encoding` and no body** (#1693). A `HEAD` request for a page with gzip, a 304 reply, and a reply with the length 0 ended with `stream error`, because the package decoded the empty body.
<!-- area: Modules -->
