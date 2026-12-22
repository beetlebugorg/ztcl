- **`ztcl::websocket` closes a connection with the code 1007 for bad UTF-8**, as RFC 6455 says. Before, such a text message or close reason stopped the reader in Tcl 9.1 mode: no later message came, and the socket stayed open after the peer left. In Tcl 8.6 mode the script got wrong text.
<!-- area: Modules -->
