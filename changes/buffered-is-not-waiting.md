<!-- area: Fixes -->
- **Output with no flush stays in the buffer, as in Tcl.** On a channel with `-blocking 0` and `-buffering full` or `line`, the event loop sent output that no `flush` had asked for. A script that collects a record and flushes at its end sent it in pieces.
