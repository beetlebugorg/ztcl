- **`ztcl::websocket close` works while `recv` or `close` waits for the token.** The command that waited raised `can't read "s(queue)"`, and a second `close` left the socket open. `recv` now gives the error `ZTCL WEBSOCKET TOKEN`.
<!-- area: Modules -->
