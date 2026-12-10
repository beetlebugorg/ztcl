- **Fixed:** a closed standard channel: the next new channel (a file, a pipe, a socket, or `chan create`) is that standard channel too, in the order stdin, stdout, stderr, as in Tcl, and `chan names` lists no closed one. On Windows a program of `exec` with no redirection writes to the `stdout` and `stderr` channels of the interp.
<!-- area: Compatibility -->
