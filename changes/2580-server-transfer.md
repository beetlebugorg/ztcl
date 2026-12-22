- **A server socket accepts connections after `interp transfer`.** The interpreter that made the server runs the accept script, whichever interpreter holds the channel, as in Tcl. Before, no interpreter accepted after a transfer.
<!-- area: Core -->
