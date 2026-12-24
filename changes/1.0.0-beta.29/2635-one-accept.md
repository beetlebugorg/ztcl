- **`socket -server` takes one connection for each event, as Tcl does (#2635, #2645).** With two clients that waited, one `vwait` ran the accept script for both, and a second `vwait` waited for ever. A busy port also held back each timer and each other channel for as long as clients came. Now they run between two connections.
<!-- area: Fixes -->
