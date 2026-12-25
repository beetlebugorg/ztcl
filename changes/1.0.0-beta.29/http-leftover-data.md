- **`http` with `-keepalive 1` closes a socket that has data left over.** Bytes after the end of a reply became the reply of the next request, and a server that answered before the end of a `-query` got the next request in place of the rest of that body.
<!-- area: Modules -->
