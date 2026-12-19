- **`open` with `NONBLOCK` gives O_NONBLOCK to the open** (#2535), as in Tcl: an open of a named pipe with no writer returns at once, where it blocked.
<!-- area: Compatibility -->
