- **Socket options:** in Tcl 9.1, `fconfigure` of a socket has `-keepalive` and `-nodelay` (TIP 344), in the list of each option and in its error messages. `-peername` of a server gives the error `can't get peername` with the code `POSIX ENOTCONN`, as Tcl does, and the list of the options of a socket keeps the order of Tcl in 8.6 and 9.1.
<!-- area: Compatibility -->
