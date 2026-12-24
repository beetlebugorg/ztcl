- **`ztcl::websocket` checks the control frames and the order of fragments.** A ping, a pong, or a close of more than 125 bytes, a frame with a reserved bit, and a new message inside a fragmented one close the connection with the code 1002. The connection kept each pong, so a peer could fill the memory with them.
<!-- area: Modules -->
