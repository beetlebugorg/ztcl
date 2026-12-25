- **The queue of `ztcl::websocket recv` has a limit.** When the messages that wait have more bytes than `-maxmessage`, the connection stops reading until `recv` takes messages. The peer waits, and no message is lost. Before, a peer could fill the memory of a script that does not call `recv`.
<!-- area: Modules -->
