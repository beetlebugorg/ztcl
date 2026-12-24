- **`-onmessage` of `ztcl::websocket` gets no message after `close`.** A message on its way to the script came after `close` freed the token, so a script that closes the token on a `close` message had the background error `no connection`. The browser version already worked this way.
<!-- area: Modules -->
