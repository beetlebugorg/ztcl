- **http11 suite file** (ts-http11): `http11.test` passes 42 tests, up from 37. The HTTP client ends a chunked reply at the empty line after the last chunk. An HTTP/1.1 reply with no `Connection` header keeps the connection open.
<!-- area: Compatibility -->
